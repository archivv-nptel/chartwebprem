# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class RebacCustomRolesController < Api::V2::Chartwebprem::BaseController
        def index
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.list_roles(tenant_id: principal.tenant_id, limit: params.fetch(:limit, 50))
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            role = service.get_role(tenant_id: principal.tenant_id, id: params[:id])
            { status: 200, body: role }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            created = service.create_role(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              role_name: params[:role_name],
              role_template: params[:role_template],
              assigned_regions: params[:assigned_regions],
              allowed_scopes: params[:allowed_scopes],
              idempotency_key: header_value('Idempotency-Key')
            )
            { status: 201, body: created }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            updated = service.update_role(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id],
              expected_version: params[:expected_version],
              role_name: params[:role_name],
              role_template: params[:role_template],
              assigned_regions: params[:assigned_regions],
              allowed_scopes: params[:allowed_scopes]
            )
            { status: 200, body: updated }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'delete',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            deleted = service.delete_role(tenant_id: principal.tenant_id, id: params[:id])
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f72_service
        end

        def request_headers
          return {} unless respond_to?(:request) && request.respond_to?(:headers)

          request.headers
        end

        def header_value(name)
          headers = request_headers
          return headers[name] if headers.respond_to?(:[])

          nil
        end
      end
    end
  end
end
