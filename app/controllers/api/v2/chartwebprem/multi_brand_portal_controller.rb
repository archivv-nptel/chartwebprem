# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # HTTP API v2 controller for R21-F08 (Multi-Brand Help Center Portal).
      class MultiBrandPortalController < Api::V2::Chartwebprem::BaseController
        def index(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:portals:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            portals = service.list_portals(
              tenant_id: principal.tenant_id,
              limit: (params[:limit] || params['limit'] || 50).to_i
            )
            { status: 200, body: { feature_id: 'R21-F08', portals: portals } }
          end
          render_dispatch(result)
        end

        def show(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:portals:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            portal = service.get_portal(
              tenant_id: principal.tenant_id,
              id: id,
              abi_version: params[:abi_version] || params['abi_version']
            )
            { status: 200, body: { feature_id: 'R21-F08', portal: portal } }
          rescue ArgumentError => e
            error_response(400, 'validation_error', e.message)
          end
          render_dispatch(result)
        end

        def create(headers:, params:)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:portals:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = service.create_portal(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              brand_name: params[:brand_name] || params['brand_name'],
              domain: params[:domain] || params['domain'],
              capabilities: params[:capabilities] || params['capabilities'],
              theme: params[:theme] || params['theme'] || {},
              abi_version: params[:abi_version] || params['abi_version'] || 'v1',
              runtime: params[:runtime] || params['runtime'] || 'wasm',
              idempotency_key: headers['Idempotency-Key'] || headers['idempotency-key']
            )
            { status: 201, body: envelope }
          rescue ArgumentError => e
            error_response(400, 'validation_error', e.message)
          end
          render_dispatch(result)
        end

        def update(headers:, id:, params:)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:portals:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = service.update_portal(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: params[:expected_version] || params['expected_version'],
              brand_name: params[:brand_name] || params['brand_name'],
              domain: params[:domain] || params['domain'],
              capabilities: params[:capabilities] || params['capabilities'],
              theme: params[:theme] || params['theme'] || {},
              abi_version: params[:abi_version] || params['abi_version'] || 'v1',
              runtime: params[:runtime] || params['runtime'] || 'wasm'
            )
            { status: 200, body: envelope }
          rescue ArgumentError => e
            error_response(400, 'validation_error', e.message)
          end
          render_dispatch(result)
        end

        def destroy(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:portals:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            body = service.delete_portal(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: body }
          end
          render_dispatch(result)
        end

        def execute_hook(headers:, id:, params:)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:portals:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = service.execute_isolate_hook(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              hook: params[:hook] || params['hook'],
              context: params[:context] || params['context'] || {}
            )
            { status: 200, body: envelope }
          rescue ArgumentError => e
            error_response(400, 'validation_error', e.message)
          end
          render_dispatch(result)
        end

        def stream(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:portals:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            sse = service.portal_stream(tenant_id: principal.tenant_id, id: id)
            {
              status: 200,
              headers: { 'Content-Type' => 'text/event-stream', 'Cache-Control' => 'no-cache' },
              body: sse
            }
          end
          render_dispatch(result)
        end

        private

        def service
          ::Chartwebprem::CompositionRoot.f08_service
        end
      end
    end
  end
end
