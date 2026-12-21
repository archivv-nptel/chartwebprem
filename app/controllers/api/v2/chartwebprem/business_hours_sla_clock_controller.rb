# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class BusinessHoursSlaClockController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_clocks(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_clock(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_clock(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              ticket_id: params[:ticket_id],
              timezone: params[:timezone],
              total_elapsed_minutes: params[:total_elapsed_minutes],
              paused_minutes: params.fetch(:paused_minutes, 0),
              pause_reason: params.fetch(:pause_reason, 'active'),
              sla_target_minutes: params[:sla_target_minutes],
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_clock(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              timezone: params[:timezone],
              total_elapsed_minutes: params[:total_elapsed_minutes],
              paused_minutes: params[:paused_minutes],
              pause_reason: params[:pause_reason],
              sla_target_minutes: params[:sla_target_minutes]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_clock(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f52_service
        end
      end
    end
  end
end
