# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # REST API v2 controller for R21-F40 P1 Meridian Revenue OS Platform Integration.
      class PlatformIntegrationController < Api::V2::Chartwebprem::BaseController
        def index(headers:, requested_tenant_id: nil, limit: 50)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem.f40.read',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            items = service.list_bridges(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { feature_id: 'R21-F40', items: items } }
          end
          render_dispatch(result)
        end

        def show(headers:, id:, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem.f40.read',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            record = service.get_bridge(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: { feature_id: 'R21-F40', record: record } }
          end
          render_dispatch(result)
        end

        def create(headers:, params:, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem.f40.write',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            envelope = service.create_bridge(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              target_platform: params[:target_platform] || params['target_platform'],
              linked_siblings: params[:linked_siblings] || params['linked_siblings'] || [],
              sdk_version: params[:sdk_version] || params['sdk_version'] || '1.0.0',
              idempotency_key: headers['Idempotency-Key'] || headers['idempotency-key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update(headers:, id:, params:, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem.f40.write',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            envelope = service.update_bridge(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: params[:expected_version] || params['expected_version'],
              target_platform: params[:target_platform] || params['target_platform'],
              linked_siblings: params[:linked_siblings] || params['linked_siblings'],
              sdk_version: params[:sdk_version] || params['sdk_version']
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy(headers:, id:, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem.f40.write',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            deleted = service.delete_bridge(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        private

        def service
          ::Chartwebprem::CompositionRoot.f40_service
        end
      end
    end
  end
end
