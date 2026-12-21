# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class PredictiveSlaSwarmController < Api::V2::Chartwebprem::BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_swarms(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_swarm(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_swarm(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              ticket_id: params[:ticket_id],
              minutes_remaining: params[:minutes_remaining],
              predicted_breach_probability: params[:predicted_breach_probability],
              alert_window_minutes: params.fetch(:alert_window_minutes, 15),
              manager_id: params[:manager_id],
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_swarm(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              minutes_remaining: params[:minutes_remaining],
              predicted_breach_probability: params[:predicted_breach_probability],
              alert_window_minutes: params[:alert_window_minutes],
              manager_id: params[:manager_id]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_swarm(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f54_service
        end
      end
    end
  end
end
