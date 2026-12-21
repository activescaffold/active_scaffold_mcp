# frozen_string_literal: true

require 'json'
require 'time'

module ActiveScaffold
  module MCP
    class WriteTool < Tool
      abstract!
      include ActiveScaffold::AttributeParams
      include Versioning

      class_attribute :mcp_readback_tool, :mcp_write_columns, instance_accessor: false

      validate :at_least_one_update
      validate :valid_timestamp_version

      def perform
        active_scaffold_config.model.transaction(requires_new: true) do
          action_name == 'create' ? do_create : update_record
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
        crud = self.class.mcp_action_name
        allowed = columns.visible_columns_names(for: record, crud_type: crud)
        unless record.authorized_for?(crud_type: crud) && (attributes.keys.map(&:to_sym) - allowed).empty?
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
        elsif record.persisted? && column.association&.habtm?
          mark_membership_change(record, column, result)
        end
        result
      end

      # Compare against a scoped, locked row within the write transaction.
      # This also protects timestamp versions without Active Record locking.
      def update_record
        check_version = self.class.mcp_version_column && mcp_argument_provided?(:expected_version)
        scope = filtered_query
        scope = scope.lock if check_version
        @record = find_if_allowed(params[:id], :update, scope)
        raise VersionConflict if check_version && mcp_version(@record) != normalized_expected_version

        update_save
      end

      class VersionConflict < StandardError; end

      private

      # Join-table writes alone leave the parent clean. Make its normal save
      # advance the version when the set of linked records actually changes.
      def mark_membership_change(record, column, targets)
        version = self.class.mcp_version_column
        return unless version
        return if record.public_send(column.name).to_set == targets.to_set

        if version == :updated_at
          record.updated_at = Time.current
        else
          record.public_send(:"#{version}_will_change!")
        end
      end

      def tool_authorized?
        return false unless super
        return create_authorized? if action_name == 'create'

        # ActiveScaffold can return [allowed, reason] when checking an update.
        Array(update_authorized?).first
      end

      def readable_record?
        active_scaffold_config.model.authorized_for?(crud_type: :read) && @record.authorized_for?(crud_type: :read)
      end

      def at_least_one_update
        return unless action_name == 'update'
        return if self.class.mcp_param_mappings.keys.any? { |key| mcp_argument_provided?(key) }

        errors.add(:base, 'Provide at least one field to update')
      end

      def valid_timestamp_version
        return unless action_name == 'update' && self.class.mcp_version_column == :updated_at

        normalized_expected_version if mcp_argument_provided?(:expected_version)
      rescue ArgumentError
        errors.add(:base, 'expected_version must be an RFC 3339 timestamp')
      end

      def normalized_expected_version
        return expected_version unless self.class.mcp_version_column == :updated_at

        Time.iso8601(expected_version.to_s).utc.iso8601(6)
      end

      def build_active_scaffold_params
        record = {}
        self.class.mcp_param_mappings.each do |argument, column|
          record[column] = public_send(argument) if mcp_argument_provided?(argument)
        end
        values = {record:, format: 'json'}
        values[:id] = id if action_name == 'update'
        values
      end

      def report_write_errors
        messages = @record.errors.full_messages
        report_error(messages.to_sentence.presence || "The #{action_name} could not be saved")
      end
    end
  end
end
