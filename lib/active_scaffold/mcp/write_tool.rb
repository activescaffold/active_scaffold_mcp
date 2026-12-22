# frozen_string_literal: true

require 'json'

module ActiveScaffold
  module MCP
    class WriteTool < Tool
      abstract!
      include ActiveScaffold::AttributeParams
      include Versioning

      class VersionConflict < StandardError; end

      class_attribute :mcp_crud_type, :mcp_readback_tool, :mcp_write_columns, instance_accessor: false

      def perform
        active_scaffold_config.model.transaction(requires_new: true) do
          perform_write
          raise ActiveRecord::Rollback unless successful?

          @record.reload
          render_result
        end
        report_write_errors unless successful?
      rescue VersionConflict
        report_error('VERSION_CONFLICT: the record has changed. Read it again before retrying.')
      rescue ActiveRecord::RecordNotFound, ActiveScaffold::RecordNotAllowed
        report_error('No accessible record found')
      rescue ActiveScaffold::ActionNotAllowed
        report_error(action_not_allowed_message)
      end

      protected

      def perform_write
        raise NotImplementedError
      end

      def write_security_options
        {crud_type: self.class.mcp_crud_type, action: self.class.mcp_action_name}
      end

      def render_result
        return render(text: JSON.generate(success: true)) unless readable_record?

        result = mcp_record_result
        primary_key = active_scaffold_config.model.primary_key.to_sym
        if self.class.mcp_readback_tool && result[:record].key?(primary_key)
          result[:readback] = {tool: self.class.mcp_readback_tool, id: @record.id}
        end
        render(text: JSON.generate(result))
      end

      def update_record_from_params(record, form_columns, attributes, ...)
        columns = self.class.mcp_write_columns || form_columns
        security = write_security_options
        allowed = columns.visible_columns_names(for: record, crud_type: self.class.mcp_crud_type)
        unless record.authorized_for?(security) && (attributes.keys.map(&:to_sym) - allowed).empty?
          raise ActiveScaffold::ActionNotAllowed
        end

        super(record, columns, attributes, ...)
      end

      def update_column_from_params(record, column, value, ...)
        super
      rescue ActiveRecord::RecordNotFound
        raise unless column.association&.habtm?

        record.errors.add(column.name, :invalid)
      end

      # A missing belongs_to target otherwise looks like an explicit clear.
      def column_value_from_param_value(record, column, value, ...)
        result = super
        if !value.nil? && result.nil? && column.association&.belongs_to?
          record.errors.add(column.name, :invalid)
        end
        result
      end

      private

      def tool_authorized?
        super && (self.class.mcp_action_name == self.class.mcp_crud_type || authorized_for?(write_security_options))
      end

      def readable_record?
        active_scaffold_config.model.authorized_for?(crud_type: :read) && @record.authorized_for?(crud_type: :read)
      end

      def build_active_scaffold_params
        record = {}
        self.class.mcp_param_mappings.each do |argument, column|
          record[column] = public_send(argument) if mcp_argument_provided?(argument)
        end
        {record:, format: 'json'}
      end

      def report_write_errors
        messages = @record.errors.full_messages
        report_error(messages.to_sentence.presence || "The #{action_name} could not be saved")
      end
    end
  end
end
