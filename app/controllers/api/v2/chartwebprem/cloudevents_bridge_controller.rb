# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # R21-F13: /api/v2/chartwebprem/cloudevents-bridge endpoints.
      class CloudeventsBridgeController < Api::V2::Chartwebprem::BaseController
        def index(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.list_events(tenant_id: principal[:tenant_id], limit: params.fetch(:limit, 50))
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            record = service.get_event(tenant_id: principal[:tenant_id], id: params[:id])
            { status: 200, body: record }
          end
          render_dispatch(result)
        end

        def create(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            enqueued = service.enqueue_event(
              tenant_id: principal[:tenant_id],
              actor_id: principal[:actor_id],
              target_url: params[:target_url],
              subject: params[:subject],
              event_type: params[:event_type] || ::Chartwebprem::Batch3::F13CloudeventsBridge::EVENT_TYPE,
              data: params[:data] || {},
              max_attempts: params[:max_attempts] || ::Chartwebprem::Batch3::F13CloudeventsBridge::DEFAULT_MAX_ATTEMPTS,
              idempotency_key: headers['Idempotency-Key'] || headers['HTTP_IDEMPOTENCY_KEY']
            )
            { status: 201, body: enqueued }
          end
          render_dispatch(result)
        end

        def update(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            updated = service.update_event(
              tenant_id: principal[:tenant_id],
              actor_id: principal[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              target_url: params[:target_url],
              data: params[:data],
              max_attempts: params[:max_attempts],
              status: params[:status]
            )
            { status: 200, body: updated }
          end
          render_dispatch(result)
        end

        def destroy(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:admin',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            deleted = service.delete_event(tenant_id: principal[:tenant_id], id: params[:id])
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        def poll(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.poll_outbox(tenant_id: principal[:tenant_id], limit: params.fetch(:limit, 25))
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def ack(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            acked = service.acknowledge_delivery(
              tenant_id: principal[:tenant_id],
              actor_id: principal[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version]
            )
            { status: 200, body: acked }
          end
          render_dispatch(result)
        end

        def stream(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            sse = service.outbox_stream(tenant_id: principal[:tenant_id], id: params[:id])
            {
              status: 200,
              headers: { 'Content-Type' => 'text/event-stream' },
              body: { sse: sse }
            }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= if @repository
                         ::Chartwebprem::CompositionRoot.f13_service(repo: @repository)
                       else
                         ::Chartwebprem::CompositionRoot.f13_service
                       end
        end

        def request_headers
          respond_to?(:request) && request ? request.headers.to_h : {}
        end

        def request_params
          respond_to?(:params) && params ? params : {}
        end
      end
    end
  end
end
