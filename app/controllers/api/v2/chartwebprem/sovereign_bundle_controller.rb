# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class SovereignBundleController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_releases(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_release(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.create_release(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              release_version: params[:release_version],
              images: params[:images],
              boot_time_sec: params.fetch(:boot_time_sec, 45),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_release(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              boot_time_sec: params[:boot_time_sec],
              images: params[:images]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_release(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f31_service
        end
      end
    end
  end
end
