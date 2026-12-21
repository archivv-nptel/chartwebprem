# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class TelemetrySloController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_windows(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_window(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_window(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              service_name: params[:service_name],
              head_sample_rate: params.fetch(:head_sample_rate, 0.1),
              latency_threshold_ms: params.fetch(:latency_threshold_ms, 500.0),
              cost_threshold_usd: params.fetch(:cost_threshold_usd, 0.05),
              target_availability: params.fetch(:target_availability, 0.999),
              traces: params[:traces] || [],
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_window(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              head_sample_rate: params.fetch(:head_sample_rate, 0.1),
              traces: params[:traces] || []
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_window(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f11_service
        end
      end
    end
  end
end
