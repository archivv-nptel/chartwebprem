# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # REST controller for R21-F23: Embedded Analytics & Executive Dashboards.
      class EmbeddedAnalyticsController < BaseController
        def index(headers: request_headers, query: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read:analytics',
            requested_tenant_id: query[:tenant_id] || query['tenant_id']
          ) do |principal|
            items = service.list_schedules(
              tenant_id: principal.tenant_id,
              limit: (query[:limit] || query['limit'] || 50).to_i
            )
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show(id:, headers: request_headers, query: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read:analytics',
            requested_tenant_id: query[:tenant_id] || query['tenant_id']
          ) do |principal|
            { status: 200, body: service.get_schedule(tenant_id: principal.tenant_id, id: id) }
          end
          render_dispatch(result)
        end

        def create(headers: request_headers, body: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write:analytics',
            requested_tenant_id: body[:tenant_id] || body['tenant_id']
          ) do |principal|
            payload = service.create_schedule(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              name: body[:name] || body['name'],
              dashboard_id: body[:dashboard_id] || body['dashboard_id'],
              cadence: body[:cadence] || body['cadence'],
              recipients: body[:recipients] || body['recipients'] || [],
              filters: body[:filters] || body['filters'] || {},
              idempotency_key: extract_idempotency_key(headers)
            )
            { status: 201, body: payload }
          end
          render_dispatch(result)
        end

        def update(id:, headers: request_headers, body: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write:analytics',
            requested_tenant_id: body[:tenant_id] || body['tenant_id']
          ) do |principal|
            payload = service.update_schedule(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: body[:expected_version] || body['expected_version'],
              cadence: body[:cadence] || body['cadence'],
              recipients: body.key?(:recipients) ? body[:recipients] : body['recipients'],
              filters: body.key?(:filters) ? body[:filters] : body['filters'],
              status: body[:status] || body['status'] || 'active'
            )
            { status: 200, body: payload }
          end
          render_dispatch(result)
        end

        def destroy(id:, headers: request_headers, query: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write:analytics',
            requested_tenant_id: query[:tenant_id] || query['tenant_id']
          ) do |principal|
            { status: 200, body: service.delete_schedule(tenant_id: principal.tenant_id, id: id) }
          end
          render_dispatch(result)
        end

        def mint_token(id:, headers: request_headers, body: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read:analytics',
            requested_tenant_id: body[:tenant_id] || body['tenant_id']
          ) do |principal|
            payload = service.mint_embed_token(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              ttl_seconds: body[:ttl_seconds] || body['ttl_seconds'] || 300
            )
            { status: 201, body: payload }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f23_service
        end

        def request_headers
          respond_to?(:request) && request ? request.headers.to_h : {}
        end

        def request_params
          respond_to?(:params) && params ? params.to_unsafe_h : {}
        end

        def extract_idempotency_key(headers)
          headers['Idempotency-Key'] || headers['HTTP_IDEMPOTENCY_KEY'] || headers['idempotency-key']
        end
      end
    end
  end
end
