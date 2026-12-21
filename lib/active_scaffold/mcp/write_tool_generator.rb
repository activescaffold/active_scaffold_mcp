# frozen_string_literal: true

module ActiveScaffold
  module MCP
    class WriteToolGenerator < ToolGenerator
      Field = Data.define(:argument, :column, :collection)

      class << self
        def generate_tool_for(controller_class:, action_name:, action_config:, mcp_config:, settings:)
          core_config = mcp_config.core
          primary_key = core_config.model.primary_key
          if primary_key.blank? || primary_key.is_a?(Array)
            raise ArgumentError, 'write tools require a single primary key'
          end

          Class.new(WriteTool).tap do |tool|
            configure_tool_class(tool, controller_class:, action_name:, core_config:, mcp_config:, settings:)
            tool.description(settings[:description] || "#{tool.title}. Omitted fields keep their values.")
            tool.read_only false
            tool.destructive false
            tool.mcp_version_column = Versioning.column_for(mcp_config)
            configure_action(tool, action_name, mcp_config, settings)
            add_fields(tool, action_config, settings)
            include_extensions(tool, settings)
            tool.prepend IdempotentWrite if settings[:idempotent]
          end
        end

        private

        def configure_action(tool, action_name, config, settings)
          if config.core.actions.include?(:show) && (show = config.settings_for(:show))
            tool.mcp_readback_tool = show[:name] || "show_#{tool_resource_name(config)}"
          end
          if action_name == :create
            tool.include ActiveScaffold::Actions::Create
            return
          end

          tool.include ActiveScaffold::Actions::Update
          columns = config.core._columns_hash
          tool.property :id, **schema_options(columns.fetch(config.core.model.primary_key.to_s)),
                             description: "Database ID of the #{singular_label(config)} to update", required: true
          return unless tool.mcp_version_column

          tool.property :expected_version, **schema_options(columns.fetch(tool.mcp_version_column.to_s)),
                                           description: 'Version from the last read. Rejects stale updates.',
                                           required: settings[:optimistic_lock] == :required
        end

        def add_fields(tool, action, settings)
          fields = write_fields(tool, action, settings[:columns])
          raise ArgumentError, "No writable columns for #{tool.tool_name}" if fields.empty?

          required = settings.fetch(:required_columns) { default_required_columns(tool, fields.keys) }
          raise ArgumentError, 'required_columns must be writable' unless (required - fields.keys).empty?

          tool.mcp_param_mappings = fields.to_h do |name, field|
            if field.collection
              add_ids_property(tool, field, required.include?(name))
            else
              add_property(tool, field.column, required.include?(name))
            end
            [field.argument, name]
          end.freeze
          tool.mcp_output_column_names = settings.fetch(:readback_columns, fields.keys)
        end

        def default_required_columns(tool, names)
          # Partial updates can omit fields whose existing values satisfy the model.
          return [] unless tool.mcp_action_name == :create

          columns = tool.active_scaffold_config.columns
          names.select { |name| columns[name]&.required?(:create) }
        end

        def write_fields(tool, action, override)
          if override
            tool.mcp_write_columns = tool.active_scaffold_config.build_action_columns(action, override)
          end
          # Tool schemas are shared. Check per-record permissions when assigning the request.
          names = override || action.columns.visible_columns_names(skip_authorization: true)
          names.filter_map do |name|
            field = field_for(tool, name)
            raise ArgumentError, "Unsupported writable column: #{name}" if !field && override

            [name, field] if field
          end.to_h
        end

        def field_for(tool, name)
          core = tool.active_scaffold_config
          association = core.model.reflect_on_association(name)
          field =
            if association&.macro == :has_and_belongs_to_many
              collection_field(association)
            elsif !association || association.belongs_to?
              key = association ? association.foreign_key : name
              column = core._columns_hash[key.to_s]
              Field.new(column.name.to_sym, column, false) if column
            end
          field if field && !reserved_argument?(tool, field.argument)
        end

        def collection_field(association)
          target = association.klass
          column = target.columns_hash[target.primary_key]
          return unless column && %w[integer string].include?(json_type(column))

          Field.new(:"#{association.name.to_s.singularize}_ids", column, true)
        end

        def add_ids_property(tool, field, required)
          items = {type: json_type(field.column)}
          items[:pattern] = '\S' if items[:type] == 'string'
          tool.property field.argument, type: 'array', items:, uniqueItems: true, required:,
                                        description: 'Replace all links with these existing IDs. Pass [] to clear.'
          # Preserve arrays and null exactly for validation, including calls made directly in Ruby.
          tool.attribute field.argument, ActiveModel::Type::Value.new
        end

        def reserved_argument?(tool, name)
          model = tool.active_scaffold_config.model
          reserved = %i[id expected_version operation_id created_at updated_at] + [model.primary_key.to_sym]
          reserved << model.locking_column.to_sym if model.respond_to?(:locking_column)
          reserved.include?(name) || tool.method_defined?(name) || tool.private_method_defined?(name)
        end

        def add_property(tool, field, required)
          options = schema_options(field)
          type = options[:type]
          options[:type] = [type, 'null'] if field.null && !required
          tool.property field.name, **options, description: field.name.humanize, required: required
          # ActionMCP maps JSON Schema union types to strings by default.
          tool.attribute field.name, {'number' => :float}.fetch(type, type.to_sym) if options[:type].is_a?(Array)
        end

        def tool_resource_name(mcp_config)
          super.singularize
        end

        def tool_resource_label(mcp_config, settings)
          super.singularize
        end
      end
    end
  end
end
