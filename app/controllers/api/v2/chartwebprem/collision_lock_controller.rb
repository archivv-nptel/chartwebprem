# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CollisionLockController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_locks(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_lock(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.acquire_lock(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              ticket_id: params[:ticket_id],
              lock_holder_id: params.fetch(:lock_holder_id, auth[:actor_id]),
              draft_text: params.fetch(:draft_text, ''),
              heartbeat_ttl_seconds: params.fetch(:heartbeat_ttl_seconds, ::Chartwebprem::Batch10::F49CollisionLock::DEFAULT_TTL_SECONDS),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_lock(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              draft_text: params[:draft_text],
              heartbeat_ttl_seconds: params[:heartbeat_ttl_seconds]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.release_lock(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f49_service
        end
      end
    end
  end
end
