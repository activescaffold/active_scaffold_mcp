# frozen_string_literal: true

require 'time'

module ActiveScaffold
  module MCP
    class UpdateTool < WriteTool
      abstract!

      validate :at_least_one_update
      validate :valid_timestamp_version

      protected

      def perform_write
        load_record_for_update
        update_save
      end

      # Compare against a scoped, locked row within the write transaction.
      # This also protects timestamp versions without Active Record locking.
      def load_record_for_update(security_options = write_security_options)
        check_version = self.class.mcp_version_column && mcp_argument_provided?(:expected_version)
        scope = filtered_query
        scope = scope.lock if check_version
        @record = find_if_allowed(params[:id], security_options, scope)
        raise VersionConflict if check_version && mcp_version(@record) != normalized_expected_version
      end

      def column_value_from_param_value(record, column, value, ...)
        result = super
        mark_membership_change(record, column, result) if record.persisted? && column.association&.habtm?
        result
      end

      private

      def tool_authorized?
        # ActiveScaffold can return [allowed, reason] when checking an update.
        super && Array(update_authorized?).first
      end

      def build_active_scaffold_params
        super.merge(id:)
      end

      def at_least_one_update
        return if self.class.mcp_param_mappings.keys.any? { |key| mcp_argument_provided?(key) }

        errors.add(:base, 'Provide at least one field to update')
      end

      def valid_timestamp_version
        return unless self.class.mcp_version_column == :updated_at

        normalized_expected_version if mcp_argument_provided?(:expected_version)
      rescue ArgumentError
        errors.add(:base, 'expected_version must be an RFC 3339 timestamp')
      end

      def normalized_expected_version
        return expected_version unless self.class.mcp_version_column == :updated_at

        Time.iso8601(expected_version.to_s).utc.iso8601(6)
      end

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
    end
  end
end
