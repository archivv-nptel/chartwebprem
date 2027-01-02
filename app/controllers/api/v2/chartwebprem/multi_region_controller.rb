# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class MultiRegionController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_shards(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_shard(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.create_shard(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              home_region: params[:home_region],
              replica_regions: params.fetch(:replica_regions, []),
              residency_locked: params.fetch(:residency_locked, true),
              edge_ttfb_ms: params.fetch(:edge_ttfb_ms, 32),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_shard(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              replica_regions: params[:replica_regions],
              edge_ttfb_ms: params[:edge_ttfb_ms]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_shard(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f36_service
        end
      end
    end
  end
end
