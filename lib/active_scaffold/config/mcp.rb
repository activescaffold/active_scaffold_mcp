# frozen_string_literal: true

module ActiveScaffold
  module Config
    class MCP < Base
      Exposure = Data.define(:action_name, :settings)

      # Global configuration and each controller use the same DSL. Only expose
      # registers a tool. Action accessors configure defaults for every variant.
      module ToolSettings
        def expose(action_name, settings = nil)
          action_name = action_name.to_sym
          options = MCP.normalize_action_settings(action_name, settings)
          key = (options[:name] || action_name).to_sym
          register_tool(key, action_name, options)
          tool = ActiveScaffold::MCP::ActionConfig.new(self, action_name, tool_key: key)
          yield tool if block_given?
          tool
        end

        def settings_for(key)
          key = key.to_sym
          return @resolved_settings[key] if @resolved_settings

          settings = effective_settings(key)
          MCP.duplicate_settings(settings) if settings
        end
        alias action_settings settings_for

        def setting_for(key, setting)
          key = key.to_sym
          setting = setting.to_sym
          return @resolved_settings[key]&.[](setting) if @resolved_settings

          tool = @tools[key]
          return unless tool || @tools.key?(:all)

          if tool&.settings&.key?(setting)
            MCP.duplicate_setting(setting, tool.settings[setting])
          else
            default_setting_for(tool ? tool.action_name : key, setting)
          end
        end

        def default_setting_for(action_name, setting)
          setting = setting.to_sym
          value = default_value(action_name.to_sym, setting)
          @resolved_settings ? value : MCP.duplicate_setting(setting, value)
        end

        def set_setting(action_name, setting, value, tool_key: nil)
          action_name = action_name.to_sym
          setting = setting.to_sym
          raise ArgumentError, 'Pass name: to expose when registering a tool' if setting == :name

          MCP.validate_setting!(action_name, setting, value)
          settings = tool_key ? @tools.fetch(tool_key).settings : (@action_defaults[action_name] ||= {})
          settings[setting] = MCP.normalize_setting(setting, value)
        end

        def method_missing(name, *args)
          return super unless args.empty? && mcp_action?(name)

          ActiveScaffold::MCP::ActionConfig.new(self, name)
        end

        def respond_to_missing?(name, include_all = false)
          mcp_action?(name) || super
        end

        private

        def register_tool(key, action_name, options)
          if options[:name] && (key == :all || action_name == :all)
            raise ArgumentError, 'all is reserved for exposing all actions'
          end

          existing = @tools[key]
          if existing
            if existing.action_name != action_name || existing.settings[:name] != options[:name]
              raise ArgumentError, "MCP tool key #{key} is already registered for #{existing.action_name}"
            end
            return if options.except(:name).empty?
          end

          @tools[key] = Exposure.new(action_name, options)
        end

        def effective_settings(key)
          tool = @tools[key]
          return unless tool || @tools.key?(:all)

          settings = defaults_for(tool ? tool.action_name : key)
          settings.merge!(tool.settings) if tool
          settings
        end

        # Match defaults_for without merging hashes. Explicit false and nil win.
        def default_value(action_name, setting)
          defaults = @action_defaults[action_name]
          return defaults[setting] if defaults&.key?(setting)

          wildcard = @tools[:all]&.settings
          return wildcard[setting] if wildcard&.key?(setting)

          filter_column_sets_for(action_name) if setting == :filter_column_sets
        end

        def filter_column_sets_for(action_name)
          filter_column_sets if action_name == :list && filter_column_sets.present?
        end

        def defaults_for(action_name)
          settings = {}
          sets = filter_column_sets_for(action_name)
          settings[:filter_column_sets] = sets if sets
          settings.merge!(@tools[:all].settings) if @tools.key?(:all)
          settings.merge!(@action_defaults.fetch(action_name, {}))
        end

        def mcp_action?(name)
          ActiveScaffold::Config::Core.config_class?(name) || registered_action?(name)
        end

        def registered_action?(name)
          @tools.each_value.any? { |tool| tool.action_name == name }
        end
      end

      extend ToolSettings
      include ToolSettings

      @tools = {}
      @action_defaults = {}

      def initialize(core_config)
        super
        @tools = self.class.duplicate_tools
        @action_defaults = self.class.duplicate_defaults
        self.filter_column_sets = self.class.filter_column_sets
      end

      cattr_accessor :filter_column_sets, instance_accessor: false, default: {}.freeze
      cattr_accessor :base_tool, instance_accessor: false,
                                 default: -> { 'ApplicationMCPTool'.safe_constantize || ActionMCP::Tool }
      cattr_accessor :settings_validator, instance_accessor: false,
                                          default: ActiveScaffold::MCP::SettingsValidator
      cattr_accessor :tool_generator, instance_accessor: false,
                                      default: ActiveScaffold::MCP::GeneratorFactory.new

      class << self
        alias filter_columns_sets filter_column_sets
        alias filter_columns_sets= filter_column_sets=

        def duplicate_tools
          @tools.transform_values { |tool| tool.with(settings: duplicate_settings(tool.settings)) }
        end

        def duplicate_defaults
          @action_defaults.transform_values { |settings| duplicate_settings(settings) }
        end

        def resolve_tool(name)
          configured_tool = public_send(:"#{name}_tool")
          configured_tool = configured_tool.call if configured_tool.respond_to?(:call)
          configured_tool.is_a?(String) ? configured_tool.constantize : configured_tool
        end

        def resolved_settings_validator
          configured_validator = settings_validator
          if !defined?(@resolved_settings_validator_source) ||
             @resolved_settings_validator_source != configured_validator
            @resolved_settings_validator_source = configured_validator
            @resolved_settings_validator =
              if configured_validator.is_a?(Class)
                configured_validator.new
              else
                configured_validator
              end
          end

          @resolved_settings_validator
        end

        def validate_setting!(action_name, setting, value)
          resolved_settings_validator.validate!(action_name, setting.to_sym => value)
        end

        def normalize_action_settings(action_name, value)
          settings =
            case value
            when nil, true
              {}
            when Array
              {columns: normalize_names(value)}
            when Hash
              value.to_h.transform_keys(&:to_sym)
            else
              raise ArgumentError, "settings for #{action_name} must be an array or hash"
            end

          resolved_settings_validator.validate!(action_name, settings)
          normalize_settings(settings)
        end

        def normalize_settings(settings)
          settings.each_with_object({}) do |(name, value), result|
            result[name] = normalize_setting(name, value)
          end
        end

        def normalize_setting(name, value)
          case name
          when :description, :label, :name then value.to_s.dup
          when :columns, :lookup_columns, :readback_columns, :required_columns then normalize_names(value)
          when :filter_columns then value.is_a?(Hash) ? normalize_operator_map(value) : normalize_names(value)
          when :filter_column_sets then normalize_filter_column_sets(value)
          when :filters then all?(value) ? :all : normalize_names(value)
          when :modules, :presenter_modules then Array(value).compact
          when :presenter then value
          else duplicate_setting(name, value)
          end
        end

        def duplicate_settings(settings)
          settings.each_with_object({}) do |(name, value), result|
            result[name] = duplicate_setting(name.to_sym, value)
          end
        end

        def duplicate_setting(name, value)
          case name
          when :description, :label, :name, :modules, :presenter_modules then value&.dup
          when :presenter then value
          else value.respond_to?(:deep_dup) ? value.deep_dup : value
          end
        end

        def normalize_operator_map(value)
          return {} if value.nil?

          value.to_h.each_with_object({}) do |(name, operators), result|
            result[name.to_sym] = operators.is_a?(Array) ? normalize_names(operators) : operators.to_sym
          end
        end

        def normalize_filter_column_sets(value)
          return {} if value.nil?

          unless value.is_a?(Hash)
            raise ArgumentError,
                  'filter_column_sets must be a hash mapping set names to operators, ' \
                  'for example: {foreign_keys: :in, timestamps: :range}'
          end

          normalize_operator_map(value)
        end

        def all?(value)
          [:all, 'all'].include?(value)
        end

        def normalize_names(value)
          Array(value).flatten.compact.map(&:to_sym).uniq
        end

        private :all?, :normalize_names
      end

      attr_reader :filter_column_sets
      attr_writer :label, :name
      alias filter_columns_sets filter_column_sets

      def label(core: @core)
        @label ? as_(@label, count: 2) : core.label(count: 2)
      end

      def name
        (@name || core.model.model_name.route_key).to_s
      end

      def filter_column_sets=(value)
        raise FrozenError, 'MCP tool settings are finalized' if @resolved_settings

        @filter_column_sets = self.class.normalize_filter_column_sets(value)
      end
      alias filter_columns_sets= filter_column_sets=

      # A reloaded controller gets a new config. Regeneration on the same
      # controller must leave its already frozen configuration untouched.
      def finalize_tool_settings!
        return if @resolved_settings

        keys = @tools.keys
        keys |= available_action_names if @tools.key?(:all)
        resolved = keys.index_with { |key| effective_settings(key) }
        # IceNine skips the members of immutable Data objects.
        @tools.each_value { |tool| tool.settings.deep_freeze! }
        @tools.freeze
        @action_defaults.deep_freeze!
        @filter_column_sets.deep_freeze!
        @resolved_settings = resolved.deep_freeze!
      end

      # Yield the registration key, scaffold action and effective settings in declaration order.
      def each_tool
        return enum_for(__method__) unless block_given?

        each_tool_key { |key, action| yield key, action, settings_for(key) }
      end

      # Readback only needs metadata for a subset of the enabled registrations.
      def each_tool_key
        return enum_for(__method__) unless block_given?

        available = available_action_names
        @tools.each do |key, tool|
          if @tools.key?(:all) && available.include?(key) && key != tool.action_name
            raise ArgumentError, "MCP tool key #{key} conflicts with the action exposed by :all"
          end
          next if key == :all || available.exclude?(tool.action_name)

          yield key, tool.action_name
        end
        return unless @tools.key?(:all)

        (available - @tools.keys).each { |name| yield name, name }
      end

      private

      def available_action_names
        core.actions.to_a | custom_action_names
      end

      def custom_action_names
        return [] unless core.respond_to?(:custom_actions)

        custom_actions = core.custom_actions
        if custom_actions.respond_to?(:keys)
          custom_actions.keys.map(&:to_sym)
        elsif custom_actions.respond_to?(:names)
          custom_actions.names.map(&:to_sym)
        else
          []
        end
      end
    end
  end
end
