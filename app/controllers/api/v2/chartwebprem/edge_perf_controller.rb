# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class EdgePerfController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_benchmarks(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_benchmark(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_benchmark(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              route_key: params[:route_key],
              baseline_samples_ms: params[:baseline_samples_ms],
              optimized_samples_ms: params[:optimized_samples_ms],
              cache_hit_rate: params.fetch(:cache_hit_rate, 0.85),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_benchmark(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              baseline_samples_ms: params[:baseline_samples_ms],
              optimized_samples_ms: params[:optimized_samples_ms],
              cache_hit_rate: params.fetch(:cache_hit_rate, 0.85)
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_benchmark(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f21_service
        end
      end
    end
  end
end
