# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/batch1/f02_omnichannel_inbox'

module Api
  module V2
    module Chartwebprem
      # REST + SSE API controller for R21-F02 (Omnichannel Unified Inbox — Web/WA/Email).
      # Delegates all authentication, RBAC, and tenant isolation to BaseController#dispatch_secured.
      class OmnichannelInboxController < BaseController
        NO_STORE_HEADERS = { 'Cache-Control' => 'no-store', 'Pragma' => 'no-cache' }.freeze
        SSE_HEADERS = NO_STORE_HEADERS.merge('Content-Type' => 'text/event-stream').freeze

        def initialize(service: nil, auth_guard: nil, repository: nil, signing_secret_provider: nil)
          @service = service
          super(auth_guard: auth_guard, repository: repository, signing_secret_provider: signing_secret_provider)
        end

        def index(headers: request_headers, params: request_params)
          res = dispatch_secured(headers: headers, required_permission: 'read') do |principal|
            items = inbox_service.list_messages(
              tenant_id: principal.tenant_id,
              channel: params[:channel] || params['channel'],
              limit: (params[:limit] || params['limit'] || 50).to_i
            )
            { status: 200, headers: NO_STORE_HEADERS, body: { messages: items, count: items.length } }
          end
          render_dispatch(res)
        end

        def show(headers: request_headers, params: request_params)
          res = dispatch_secured(headers: headers, required_permission: 'read') do |principal|
            msg = inbox_service.get_message(tenant_id: principal.tenant_id, id: extract_param(params, :id))
            { status: 200, headers: NO_STORE_HEADERS, body: { message: msg } }
          end
          render_dispatch(res)
        end

        def create(headers: request_headers, params: request_params)
          res = dispatch_secured(headers: headers, required_permission: 'write') do |principal|
            result = inbox_service.create_message(**create_args(principal, headers, params))
            { status: result[:replayed] ? 200 : 201, headers: NO_STORE_HEADERS, body: result }
          rescue ArgumentError => e
            error_response(400, 'invalid_payload', e.message)
          end
          render_dispatch(res)
        end

        def update(headers: request_headers, params: request_params)
          res = dispatch_secured(headers: headers, required_permission: 'write') do |principal|
            result = inbox_service.update_message(**update_args(principal, params))
            { status: 200, headers: NO_STORE_HEADERS, body: result }
          rescue ArgumentError => e
            error_response(400, 'invalid_payload', e.message)
          end
          render_dispatch(res)
        end

        def destroy(headers: request_headers, params: request_params)
          res = dispatch_secured(headers: headers, required_permission: 'delete') do |principal|
            result = inbox_service.delete_message(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: extract_param(params, :id),
              signing_secret: optional_signing_secret
            )
            { status: 200, headers: NO_STORE_HEADERS, body: result }
          end
          render_dispatch(res)
        end

        def stream(headers: request_headers, params: request_params)
          res = dispatch_secured(headers: headers, required_permission: 'read') do |principal|
            sse_body = inbox_service.stream_events(
              tenant_id: principal.tenant_id,
              limit: (extract_param(params, :limit) || 20).to_i
            )
            { status: 200, headers: SSE_HEADERS, body: sse_body }
          end
          render_sse_or_dispatch(res)
        end

        private

        def inbox_service
          @service ||= ::Chartwebprem::CompositionRoot.f02_service
        end

        def create_args(principal, headers, params)
          {
            tenant_id: principal.tenant_id,
            actor_id: principal.actor_id,
            channel: extract_param(params, :channel),
            body: extract_param(params, :body),
            sender: extract_param(params, :sender),
            thread_id: extract_param(params, :thread_id),
            metadata: extract_param(params, :metadata) || {},
            expected_sha256: extract_param(params, :expected_sha256),
            idempotency_key: idempotency_header(headers),
            signing_secret: optional_signing_secret
          }
        end

        def update_args(principal, params)
          {
            tenant_id: principal.tenant_id,
            actor_id: principal.actor_id,
            id: extract_param(params, :id),
            expected_version: extract_param(params, :expected_version),
            body: extract_param(params, :body),
            status: extract_param(params, :status),
            metadata: extract_param(params, :metadata),
            expected_sha256: extract_param(params, :expected_sha256),
            signing_secret: optional_signing_secret
          }
        end

        def idempotency_header(headers)
          return nil unless headers.respond_to?(:each)

          headers.each do |key, value|
            norm = key.to_s.downcase.sub(/^http_/, '').tr('_', '-')
            return value.to_s.strip if norm == 'idempotency-key' && !value.to_s.strip.empty?
          end
          nil
        end

        def optional_signing_secret
          return nil unless @signing_secret_provider

          @signing_secret_provider.call.to_s
        end

        def extract_param(params, key)
          return nil unless params.is_a?(Hash) || params.respond_to?(:[])

          params[key] || params[key.to_s]
        end

        def request_headers
          respond_to?(:request) && request ? request.headers.to_h : {}
        end

        def request_params
          respond_to?(:params) ? params : {}
        end

        def render_sse_or_dispatch(res)
          return render_dispatch(res) unless res[:status] == 200 && respond_to?(:render)

          res[:headers].each { |k, v| response.set_header(k, v) } if respond_to?(:response) && response
          render plain: res[:body], status: :ok
        end
      end
    end
  end
end
