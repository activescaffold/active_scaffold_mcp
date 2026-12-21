# frozen_string_literal: true

require 'rails/generators'
require 'rails/generators/active_record'

module ActiveScaffold
  module MCP
    class InstallGenerator < Rails::Generators::Base
      include ActiveRecord::Generators::Migration

      namespace 'active_scaffold_mcp:install'
      source_root File.expand_path('templates', __dir__)
      desc 'Install the optional operation store for idempotent ActiveScaffold MCP tools.'

      def install_operation_store
        template 'mcp_operation.rb.tt', 'app/models/mcp_operation.rb'
        migration_template 'create_mcp_operations.rb.tt', 'db/migrate/create_mcp_operations.rb'
      end
    end
  end
end
