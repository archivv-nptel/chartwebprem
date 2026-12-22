# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class SdkGrantsController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_grants(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_grant(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.create_grant(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              name: params[:name],
              scopes: params[:scopes],
              sdk_targets: params[:sdk_targets] || %w[typescript ruby],
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_grant(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              scopes: params[:scopes],
              sdk_targets: params[:sdk_targets],
              status: params[:status] || 'active'
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_grant(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f16_service
        end
      end
    end
  end
end
