# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class OfflinePwaController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_cursors(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_cursor(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_cursor(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              device_id: params[:device_id],
              lighthouse_pwa_score: params.fetch(:lighthouse_pwa_score, 100),
              pending_ops: params.fetch(:pending_ops, []),
              push_enabled: params.fetch(:push_enabled, true),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_cursor(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              incoming_ops: params.fetch(:incoming_ops, []),
              lighthouse_pwa_score: params[:lighthouse_pwa_score],
              push_enabled: params[:push_enabled]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_cursor(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f34_service
        end
      end
    end
  end
end
