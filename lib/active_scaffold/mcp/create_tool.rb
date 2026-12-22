# frozen_string_literal: true

module ActiveScaffold
  module MCP
    class CreateTool < WriteTool
      abstract!

      protected

      def perform_write
        do_create
      end

      private

      def tool_authorized?
        super && create_authorized?
      end
    end
  end
end
