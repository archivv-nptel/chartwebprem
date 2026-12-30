# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F38 Standalone Web Application endpoints.
      class StandaloneWebController < BaseController
        def index(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:standalone_web:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            shells = service.list_shells(
              tenant_id: principal.tenant_id,
              limit: params.fetch(:limit, 50)
            )
            { status: 200, body: { feature_id: 'R21-F38', shells: shells } }
          end
          render_dispatch(result)
        end

        def show(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:standalone_web:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            shell = service.get_shell(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: { feature_id: 'R21-F38', record: shell } }
          end
          render_dispatch(result)
        end

        def create(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:standalone_web:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.create_shell(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              workspace_name: params[:workspace_name],
              enabled_routes: params.fetch(:enabled_routes, ::Chartwebprem::Batch8::F38StandaloneWeb::REQUIRED_ROUTES),
              onboarding_total_steps: params.fetch(:onboarding_total_steps, 5),
              onboarding_completed_steps: params.fetch(:onboarding_completed_steps, 0),
              idempotency_key: headers['Idempotency-Key'] || headers['idempotency-key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'invalid_argument', e.message))
        end

        def update(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:standalone_web:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.update_shell(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: params[:expected_version],
              workspace_name: params[:workspace_name],
              enabled_routes: params[:enabled_routes],
              onboarding_total_steps: params[:onboarding_total_steps],
              onboarding_completed_steps: params[:onboarding_completed_steps]
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'invalid_argument', e.message))
        end

        def destroy(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:standalone_web:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            deleted = service.delete_shell(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        private

        def service
          ::Chartwebprem::CompositionRoot.f38_service
        end
      end
    end
  end
end
