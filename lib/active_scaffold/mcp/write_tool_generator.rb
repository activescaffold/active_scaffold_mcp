# frozen_string_literal: true

require 'active_scaffold/mcp/write_property'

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

          crud_type = action_config.crud_type.to_sym
          Class.new(crud_type == :create ? CreateTool : UpdateTool).tap do |tool|
            tool.mcp_crud_type = crud_type
            configure_tool_class(tool, controller_class:, action_name:, core_config:, mcp_config:, settings:)
            tool.description(settings[:description] || "#{tool.title}. Omitted fields keep their values.")
            tool.read_only false
            tool.destructive false
            configure_action(tool, mcp_config, settings)
            add_fields(tool, action_config, settings)
            include_extensions(tool, settings)
            tool.prepend IdempotentWrite if settings[:idempotent]
          end
        end

        private

        def readback_tool_name(config)
          named_show = nil
          config.each_tool_key do |key, action|
            next unless action == :show

            name = config.setting_for(key, :name)
            return "show_#{tool_resource_name(config)}" unless name

            named_show ||= name
          end
          named_show
        end

        def configure_action(tool, config, settings)
          tool.mcp_readback_tool = readback_tool_name(config)
          if tool.mcp_crud_type == :create
            tool.mcp_version_column = Versioning.readback_column_for(config)
            tool.include ActiveScaffold::Actions::Create
            return
          end

          tool.mcp_version_column = Versioning.column_for(config, settings[:optimistic_lock])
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

          install_fields(tool, fields, required, settings.fetch(:properties, {}))
          tool.mcp_output_column_names = settings.fetch(:readback_columns, fields.keys)
        end

        def install_fields(tool, fields, required, overrides)
          properties = overrides.transform_keys(&:to_sym)
          tool.mcp_param_mappings = fields.to_h do |name, field|
            options = properties.delete(field.argument) || properties.delete(name) || {}
            property = WriteProperty.new(tool, name, field, schema_options(field.column))
            property.install(required.include?(name), options)
            [field.argument, name]
          end.freeze
          return if properties.empty?

          raise ArgumentError, "Unknown or duplicate write properties: #{properties.keys.to_sentence}"
        end

        def default_required_columns(tool, names)
          # Partial updates can omit fields whose existing values satisfy the model.
          return [] unless tool.mcp_crud_type == :create

          columns = tool.active_scaffold_config.columns
          names.select { |name| columns[name]&.required?(:create) }
        end

        def write_fields(tool, action, override)
          if override
            tool.mcp_write_columns = tool.active_scaffold_config.build_action_columns(action, override)
          elsif tool.mcp_action_name != tool.mcp_crud_type
            # The standard save methods pass the create/update form, even for plugin actions.
            tool.mcp_write_columns = action.columns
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

        def reserved_argument?(tool, name)
          model = tool.active_scaffold_config.model
          reserved = %i[id expected_version operation_id created_at updated_at] + [model.primary_key.to_sym]
          reserved << model.locking_column.to_sym if model.respond_to?(:locking_column)
          reserved.include?(name) || tool.method_defined?(name) || tool.private_method_defined?(name)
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
