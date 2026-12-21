# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F27: SSO SAML/OIDC, SCIM & Immutable Audit Log
      class SsoScimController < Api::V2::Chartwebprem::BaseController
        def index(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:sso_scim:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            items = f27_service.list_syncs(
              tenant_id: principal.tenant_id,
              limit: (params[:limit] || params['limit'] || 50).to_i
            )
            { status: 200, body: { items: items, feature_id: 'R21-F27' } }
          end
          render_dispatch(result)
        end

        def show(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:sso_scim:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            record = f27_service.get_sync(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: { record: record, feature_id: 'R21-F27' } }
          end
          render_dispatch(result)
        end

        def create(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:sso_scim:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            body = f27_service.create_sync(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              provider: params[:provider] || params['provider'],
              issuer: params[:issuer] || params['issuer'],
              group_mappings: params[:group_mappings] || params['group_mappings'] || {},
              external_id: params[:external_id] || params['external_id'],
              idempotency_key: headers['Idempotency-Key'] || headers['idempotency-key']
            )
            { status: 201, body: body }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        def update(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:sso_scim:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            body = f27_service.update_sync(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: (params[:expected_version] || params['expected_version']).to_i,
              provider: params[:provider] || params['provider'],
              issuer: params[:issuer] || params['issuer'],
              group_mappings: params[:group_mappings] || params['group_mappings'],
              external_id: params[:external_id] || params['external_id']
            )
            { status: 200, body: body }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        def destroy(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:sso_scim:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            body = f27_service.delete_sync(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: body }
          end
          render_dispatch(result)
        end

        private

        def f27_service
          ::Chartwebprem::CompositionRoot.f27_service(repo: @repository)
        end
      end
    end
  end
end
