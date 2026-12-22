# frozen_string_literal: true

module ActiveScaffold
  module MCP
    module Versioning
      extend ActiveSupport::Concern

      included do
        class_attribute :mcp_version_column, instance_accessor: false
      end

      # Readback needs a version when any exposed update form uses locking.
      def self.update_settings(config)
        config.core.actions.each do |name|
          next unless config.exposed?(name) && config.core[name]&.crud_type == :update

          settings = config.settings_for(name)
          return settings unless settings[:optimistic_lock] == false
        end
        nil
      end

      def self.column_for(config, settings = update_settings(config))
        return unless settings && settings[:optimistic_lock] != false

        model = config.core.model
        columns = config.core._columns_hash
        locking_column = model.respond_to?(:locking_column) ? model.locking_column : 'lock_version'
        return locking_column.to_sym if columns.key?(locking_column.to_s)
        return :updated_at if columns.key?('updated_at')
        return if [nil, :auto].include?(settings[:optimistic_lock])

        raise ArgumentError, "No locking column or updated_at for #{model.name}"
      end

      private

      def mcp_record_result
        result = {record: mcp_record_hash(@record, mcp_output_columns)}
        column = self.class.mcp_version_column
        if column && active_scaffold_config.model.authorized_for?(crud_type: :read, column:) &&
           @record.authorized_for?(crud_type: :read, column:)
          result[:version] = mcp_version(@record)
        end
        result
      end

      def mcp_version(record)
        column = self.class.mcp_version_column
        value = record.public_send(column)
        column == :updated_at ? value&.utc&.iso8601(6) : value
      end
    end
  end
end
