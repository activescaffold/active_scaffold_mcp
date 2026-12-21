# frozen_string_literal: true

require 'digest'
require 'json'

module ActiveScaffold
  module MCP
    # Prepend to the concrete tool so ActionMCP still runs validation and
    # authorization callbacks for a replay, without invoking the write again.
    module IdempotentWrite
      extend ActiveSupport::Concern

      prepended do
        idempotent true
        property :operation_id, type: 'string', format: 'uuid', required: true,
                                description: 'Client-generated UUID. Reuse only to retry the same request.'
      end

      def initialize(attributes = {})
        @operation_arguments = attributes.deep_stringify_keys.except('operation_id')
        super
      end

      def perform
        return report_error('An authenticated user is required for idempotent writes') unless current_user&.id

        digest = Digest::SHA256.hexdigest(JSON.generate(canonical_arguments(@operation_arguments)))
        key = {tool_name: self.class.tool_name, user_id: current_user.id, operation_id: operation_id.downcase}
        operation = claim_operation(key, digest)
        return replay_operation(operation, digest) unless operation.previously_new_record?

        save_operation_response(operation) { super }
      end

      private

      def claim_operation(key, digest)
        ::MCPOperation.prune_expired!
        # Expired keys can survive a bounded cleanup when the backlog is large.
        ::MCPOperation.where(**key, expires_at: ..Time.current).delete_all
        ::MCPOperation.find_or_create_by!(key) do |operation|
          operation.request_digest = digest
          operation.status = 'pending'
          operation.expires_at = 7.days.from_now
        end
      end

      def save_operation_response(operation)
        yield
        operation.update!(response: @response.to_h, status: @response.error? ? 'failed' : 'succeeded')
      rescue StandardError
        failure = {isError: true, content: [{type: 'text', text: 'An unexpected error occurred.'}]}
        operation.update!(response: failure, status: 'failed')
        raise
      end

      def replay_operation(operation, digest)
        if operation.request_digest != digest
          return report_error('IDEMPOTENCY_KEY_REUSED: operation_id was already used with different input')
        end
        if operation.status == 'pending'
          return report_error('OPERATION_IN_PROGRESS: the original request has not completed')
        end

        response = operation.response
        @response.set_structured_content(response['structuredContent']) if response['structuredContent']
        response.fetch('content').each do |content|
          if response['isError']
            report_error(content.fetch('text'))
          elsif content['type'] == 'text'
            render(text: content.fetch('text'))
          else
            @response.add(content)
          end
        end
      end

      def canonical_arguments(value)
        case value
        when Hash
          value.keys.sort.index_with { |key| canonical_arguments(value[key]) }
        when Array
          value.map { |item| canonical_arguments(item) }
        else
          value
        end
      end
    end
  end
end
