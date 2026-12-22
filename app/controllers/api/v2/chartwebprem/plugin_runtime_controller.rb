# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # REST controller for R21-F32 (Sandboxed Plugin & Marketplace Hook Runtime).
      class PluginRuntimeController < Api::V2::Chartwebprem::BaseController
        def index(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:extensions:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            limit = (params[:limit] || params['limit'] || 50).to_i
            items = f32_service.list_extensions(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { feature_id: 'R21-F32', items: items } }
          end
          render_dispatch(result)
        end

        def show(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:extensions:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            item = f32_service.get_extension(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: { feature_id: 'R21-F32', record: item } }
          end
          render_dispatch(result)
        end

        def create(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:extensions:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            idem_key = headers['Idempotency-Key'] || headers['idempotency-key']
            envelope = f32_service.install_extension(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              slug: params[:slug] || params['slug'],
              version: params[:version] || params['version'],
              capabilities: params[:capabilities] || params['capabilities'],
              hooks: params[:hooks] || params['hooks'] || [],
              idempotency_key: idem_key
            )
            { status: 201, body: envelope }
          rescue ArgumentError => e
            { status: 400, body: { error: 'validation_error', message: e.message } }
          end
          render_dispatch(result)
        end

        def update(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:extensions:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = f32_service.update_extension(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: params[:expected_version] || params['expected_version'],
              version: params[:version] || params['version'],
              capabilities: params[:capabilities] || params['capabilities'],
              hooks: params[:hooks] || params['hooks'],
              status: params[:status] || params['status']
            )
            { status: 200, body: envelope }
          rescue ArgumentError => e
            { status: 400, body: { error: 'validation_error', message: e.message } }
          end
          render_dispatch(result)
        end

        def destroy(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:extensions:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            body = f32_service.delete_extension(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: body }
          end
          render_dispatch(result)
        end

        def invoke_hook(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:extensions:execute',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            body = f32_service.invoke_hook(
              tenant_id: principal.tenant_id,
              id: id,
              hook_name: params[:hook_name] || params['hook_name'],
              payload: params[:payload] || params['payload'] || {}
            )
            status = body[:degraded_mode] ? 503 : 200
            { status: status, body: body }
          rescue ArgumentError => e
            { status: 400, body: { error: 'validation_error', message: e.message } }
          end
          render_dispatch(result)
        end

        private

        def f32_service
          ::Chartwebprem::CompositionRoot.f32_service
        end
      end
    end
  end
end
