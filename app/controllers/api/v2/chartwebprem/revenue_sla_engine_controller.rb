# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class RevenueSlaEngineController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_sla_policies(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_sla_policy(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_sla_policy(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              account_external_id: params[:account_external_id],
              arr_tier: params[:arr_tier],
              days_to_renewal: params.fetch(:days_to_renewal, 180),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_sla_policy(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              arr_tier: params[:arr_tier],
              days_to_renewal: params[:days_to_renewal]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_sla_policy(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f51_service
        end
      end
    end
  end
end
