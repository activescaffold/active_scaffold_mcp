# frozen_string_literal: true

module ActiveScaffold
  module MCP
    module Operation
      extend ActiveSupport::Concern

      included do
        validates :tool_name, :user_id, :operation_id, :request_digest, :expires_at, presence: true
        validates :status, inclusion: {in: %w[pending succeeded failed]}
      end

      class_methods do
        def prune_expired!(limit: 100)
          where(expires_at: ..Time.current).limit(limit).delete_all
        end
      end

      def response
        JSON.parse(response_json)
      end

      def response=(value)
        self.response_json = JSON.generate(value)
      end
    end
  end
end
