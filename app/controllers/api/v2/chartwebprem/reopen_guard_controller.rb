# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class ReopenGuardController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_guards(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_guard(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_guard(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              ticket_id: params[:ticket_id],
              follow_up_window_hours: params.fetch(:follow_up_window_hours, 72),
              customer_opted_out: params.fetch(:customer_opted_out, false),
              outcome: params.fetch(:outcome, 'pending_check'),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_guard(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              outcome: params[:outcome],
              customer_opted_out: params[:customer_opted_out]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_guard(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f46_service
        end
      end
    end
  end
end
