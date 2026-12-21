# frozen_string_literal: true

module ActiveScaffold
  module MCP
    class WriteProperty
      FORM_FORMATS = {email: 'email', url: 'uri'}.freeze
      TYPES = %w[integer number string boolean].freeze

      def initialize(tool, name, field, schema)
        @tool = tool
        @field = field
        @schema = schema
        columns = tool.active_scaffold_config.columns
        column = columns[name]
        @schema[:format] = 'uuid' if field.column.type == :uuid
        @schema[:format] ||= FORM_FORMATS[column.form_ui]
        @constraints = column.constraints(tool.mcp_action_name)
        # A belongs_to argument may have separate validations on its foreign key.
        foreign_key = columns[field.argument] unless field.collection || name == field.argument
        @value_constraints = foreign_key ? foreign_key.constraints(tool.mcp_action_name) : @constraints
      end

      def install(required, overrides)
        options = schema_keywords(overrides)
        required = options.delete(:required) if options.key?(:required)
        raise ArgumentError, 'required must be boolean' unless [true, false].include?(required)

        if @field.collection
          install_collection(required, options)
        else
          install_scalar(required, options)
        end
      end

      private

      def schema_keywords(options)
        options.transform_keys { |key| key.to_s.camelize(:lower).to_sym }
      end

      def install_scalar(required, overrides)
        options = scalar_schema.merge(overrides).compact
        type, nullable = scalar_type(options, required)
        options[:type] = nullable ? [type, 'null'] : type
        if options[:enum].is_a?(Array)
          options[:enum] = options[:enum].compact.uniq
          options[:enum] << nil if nullable
        end
        @tool.property @field.argument, **options, required: required
        # ActionMCP maps JSON Schema union types to strings by default.
        @tool.attribute @field.argument, {'number' => :float}.fetch(type, type.to_sym) if nullable
      end

      def scalar_type(options, required)
        type = options[:type]
        nullable = !required && nullable?
        if type.is_a?(Array) && type.size == 2 && type.include?('null')
          type = (type - ['null']).first
          nullable = true
        end
        nullable = options.delete(:nullable) if options.key?(:nullable)
        raise ArgumentError, "Invalid scalar type for #{@field.argument}" unless TYPES.include?(type)
        raise ArgumentError, 'nullable must be boolean' unless [true, false].include?(nullable)

        [type, nullable]
      end

      def scalar_schema
        options = @schema.merge(description: @field.argument.to_s.humanize)
        options[:type] = 'string' if @value_constraints.rails_enum?
        options[:enum] = @value_constraints.enum
        case options[:type]
        when 'string'
          options[:minLength] = @value_constraints.min_length
          options[:maxLength] = @value_constraints.max_length
        when 'integer', 'number'
          add_numeric_constraints(options)
        end
        options
      end

      def nullable?
        @field.column.null && [@constraints, @value_constraints].uniq.all?(&:nullable?)
      end

      def add_numeric_constraints(options)
        constraints = @value_constraints
        options[:minimum] = json_number(constraints.minimum)
        options[:maximum] = json_number(constraints.maximum)
        options[:exclusiveMinimum] = json_number(constraints.exclusive_minimum)
        options[:exclusiveMaximum] = json_number(constraints.exclusive_maximum)
        if constraints.integer?
          options[:type] = 'integer'
          options[:multipleOf] = 2 if constraints.even?
          options[:not] = {type: 'integer', multipleOf: 2} if constraints.odd?
        elsif constraints.scale && @field.column.type == :decimal
          options[:multipleOf] = 10.0**-constraints.scale
        end
      end

      # ActiveSupport serializes BigDecimal as a string, which JSON Schema rejects for numeric limits.
      def json_number(value)
        value.is_a?(BigDecimal) ? value.to_f : value
      end

      def install_collection(required, overrides)
        items = @schema.compact
        items[:pattern] = '\S' if items[:type] == 'string'
        options = {type: 'array', uniqueItems: true, minItems: @constraints.min_length,
                   maxItems: @constraints.max_length,
                   description: 'Replace all links with these existing IDs. Pass [] to clear.'}
        options.merge!(overrides)
        item_options = options.fetch(:items, {})
        raise ArgumentError, 'items must be a hash' unless item_options.is_a?(Hash)

        options[:items] = items.merge(schema_keywords(item_options)).compact
        unless options[:type] == 'array' && options[:items][:type] == @schema[:type] && !options[:nullable]
          raise ArgumentError, "Expected an array of IDs for #{@field.argument}"
        end

        @tool.property @field.argument, **options.except(:nullable).compact, required: required
        # Preserve arrays and null exactly for validation, including calls made directly in Ruby.
        @tool.attribute @field.argument, ActiveModel::Type::Value.new
      end
    end
  end
end
