# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class McpActionEngineController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_procedures(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_procedure(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_procedure(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              procedure_name: params[:procedure_name],
              tool_name: params[:tool_name],
              amount_cents: params.fetch(:amount_cents, 0),
              spend_cap_cents: params.fetch(:spend_cap_cents, 5000),
              params_json: params.fetch(:params_json, {}),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_procedure(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              amount_cents: params[:amount_cents],
              spend_cap_cents: params[:spend_cap_cents]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_procedure(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f41_service
        end
      end
    end
  end
end
