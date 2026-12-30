# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # REST API v2 controller for R21-F39 Native Offline-First Desktop Application.
      class DesktopAppController < Api::V2::Chartwebprem::BaseController
        def index(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'desktop_app:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            limit = (params[:limit] || params['limit'] || 50).to_i
            clients = service.list_clients(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { clients: clients } }
          end
          render_dispatch(result)
        end

        def show(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'desktop_app:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            client = service.get_client(
              tenant_id: principal.tenant_id,
              id: params[:id] || params['id']
            )
            { status: 200, body: { client: client } }
          end
          render_dispatch(result)
        end

        def create(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'desktop_app:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            payload = service.register_client(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              platform: params[:platform] || params['platform'],
              app_version: params[:app_version] || params['app_version'],
              sqlcipher_enabled: fetch_bool(params, :sqlcipher_enabled, default: true),
              air_gapped_mode: fetch_bool(params, :air_gapped_mode, default: false),
              idempotency_key: headers['Idempotency-Key'] || headers['idempotency-key']
            )
            { status: 201, body: payload }
          end
          render_dispatch(result)
        end

        def update(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'desktop_app:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            payload = service.update_client(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id] || params['id'],
              expected_version: params[:expected_version] || params['expected_version'],
              app_version: params.key?(:app_version) ? params[:app_version] : params['app_version'],
              sqlcipher_enabled: optional_param(params, :sqlcipher_enabled),
              air_gapped_mode: optional_param(params, :air_gapped_mode)
            )
            { status: 200, body: payload }
          end
          render_dispatch(result)
        end

        def destroy(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'desktop_app:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            payload = service.delete_client(
              tenant_id: principal.tenant_id,
              id: params[:id] || params['id']
            )
            { status: 200, body: payload }
          end
          render_dispatch(result)
        end

        def reconcile_delta(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'desktop_app:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            payload = service.reconcile_delta(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id] || params['id'],
              client_rev: params[:client_rev] || params['client_rev'],
              local_changes: params[:local_changes] || params['local_changes'] || []
            )
            status = payload[:conflict] ? 409 : 200
            { status: status, body: payload }
          end
          render_dispatch(result)
        end

        private

        def service
          ::Chartwebprem::CompositionRoot.f39_service
        end

        def fetch_bool(params, key, default:)
          raw = optional_param(params, key)
          return default if raw.nil?

          raw == true || raw.to_s == 'true'
        end

        def optional_param(params, key)
          return params[key] if params.key?(key)

          str_key = key.to_s
          params.key?(str_key) ? params[str_key] : nil
        end
      end
    end
  end
end
