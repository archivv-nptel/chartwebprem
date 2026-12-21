# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class PromptAbExperimentationController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_experiments(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_experiment(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_experiment(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              experiment_key: params[:experiment_key],
              customer_key: params[:customer_key],
              treatment_split_pct: params.fetch(:treatment_split_pct, 50),
              cuped_enabled: params.fetch(:cuped_enabled, true),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_experiment(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              treatment_split_pct: params[:treatment_split_pct],
              cuped_enabled: params[:cuped_enabled]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_experiment(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f66_service
        end
      end
    end
  end
end
