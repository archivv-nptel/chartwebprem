# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CallbackBookingCardController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_bookings(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_booking(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_booking(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              ticket_id: params[:ticket_id],
              booking_mode: params[:booking_mode],
              scheduled_at_utc: params[:scheduled_at_utc],
              booking_state: params.fetch(:booking_state, 'scheduled'),
              no_show_requeue_enabled: params.fetch(:no_show_requeue_enabled, true),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_booking(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              booking_mode: params[:booking_mode],
              scheduled_at_utc: params[:scheduled_at_utc],
              booking_state: params[:booking_state],
              no_show_requeue_enabled: params[:no_show_requeue_enabled]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_booking(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f62_service
        end
      end
    end
  end
end
