# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class SupportMcpServerController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_tool_bindings(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_tool_binding(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_tool_binding(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              tool_name: params[:tool_name],
              r22_scope: params[:r22_scope],
              per_key_rpm_cap: params.fetch(:per_key_rpm_cap, 60),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_tool_binding(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              r22_scope: params[:r22_scope],
              per_key_rpm_cap: params[:per_key_rpm_cap]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_tool_binding(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f73_service
        end
      end
    end
  end
end
