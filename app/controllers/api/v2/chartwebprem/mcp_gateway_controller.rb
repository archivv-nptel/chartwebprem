# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F12 Typed MCP Server & Tool-Schema Contract endpoints.
      class McpGatewayController < BaseController
        def index
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'read',
            requested_tenant_id: request_params[:tenant_id]
          ) do |principal|
            items = service.list_invocations(
              tenant_id: principal.tenant_id,
              limit: request_params.fetch(:limit, 50)
            )
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'read',
            requested_tenant_id: request_params[:tenant_id]
          ) do |principal|
            record = service.get_invocation(tenant_id: principal.tenant_id, id: request_params[:id])
            { status: 200, body: { record: record } }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'write',
            requested_tenant_id: request_params[:tenant_id]
          ) do |principal|
            payload = service.create_tool_invocation(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              tool_name: request_params[:tool_name],
              schema: request_params[:schema],
              arguments: request_params[:arguments],
              capability_token: request_params[:capability_token],
              mutating: request_params.fetch(:mutating, false),
              requires_approval: request_params.fetch(:requires_approval, false),
              idempotency_key: idempotency_header
            )
            status = payload[:blocked] ? 503 : 201
            { status: status, body: payload }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'write',
            requested_tenant_id: request_params[:tenant_id]
          ) do |principal|
            payload = service.update_invocation(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: request_params[:id],
              expected_version: request_params[:expected_version],
              arguments: request_params[:arguments],
              schema: request_params[:schema],
              status: request_params[:status]
            )
            { status: 200, body: payload }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'delete',
            requested_tenant_id: request_params[:tenant_id]
          ) do |principal|
            payload = service.delete_invocation(tenant_id: principal.tenant_id, id: request_params[:id])
            { status: 200, body: payload }
          end
          render_dispatch(result)
        end

        def approve
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'admin',
            requested_tenant_id: request_params[:tenant_id]
          ) do |principal|
            payload = service.approve_invocation(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: request_params[:id],
              expected_version: request_params[:expected_version],
              decision_note: request_params[:decision_note]
            )
            status = payload[:blocked] ? 503 : 200
            { status: status, body: payload }
          end
          render_dispatch(result)
        end

        def reject
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'admin',
            requested_tenant_id: request_params[:tenant_id]
          ) do |principal|
            payload = service.reject_invocation(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: request_params[:id],
              expected_version: request_params[:expected_version],
              decision_note: request_params[:decision_note]
            )
            { status: 200, body: payload }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f12_service
        end

        def request_headers
          return request.headers if respond_to?(:request) && request.respond_to?(:headers)

          {}
        end

        def request_params
          return params if respond_to?(:params)

          {}
        end

        def idempotency_header
          headers = request_headers
          return nil unless headers.respond_to?(:[])

          headers['Idempotency-Key'] || headers['HTTP_IDEMPOTENCY_KEY']
        end
      end
    end
  end
end
