# frozen_string_literal: true

module ActiveScaffold
  module MCP
    class ActionConfig
      attr_reader :action_name

      def initialize(owner, action_name, tool_key: nil)
        @owner = owner
        @tool_key = tool_key
        @action_name = action_name.to_sym
      end

      def [](setting)
        return @owner.setting_for(@tool_key, setting) if @tool_key

        @owner.default_setting_for(@action_name, setting)
      end

      def []=(setting, value)
        @owner.set_setting(@action_name, setting, value, tool_key: @tool_key)
      end

      def method_missing(name, *args)
        if args.length == 1 && name.end_with?('=')
          self[name.to_s.delete_suffix('=')] = args.first
        elsif args.empty?
          self[name]
        else
          super
        end
      end

      def respond_to_missing?(_name, _include_all = false)
        true
      end
    end
  end
end
