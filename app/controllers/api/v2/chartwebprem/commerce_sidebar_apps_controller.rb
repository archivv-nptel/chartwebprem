# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CommerceSidebarAppsController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_actions(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_action(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_action(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              provider: params[:provider],
              action_type: params[:action_type],
              order_reference: params[:order_reference],
              refund_amount_cents: params.fetch(:refund_amount_cents, 0),
              max_refund_cap_cents: params.fetch(:max_refund_cap_cents, 50_000),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_action(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              provider: params[:provider],
              action_type: params[:action_type],
              order_reference: params[:order_reference],
              refund_amount_cents: params[:refund_amount_cents],
              max_refund_cap_cents: params[:max_refund_cap_cents]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_action(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f75_service
        end
      end
    end
  end
end
