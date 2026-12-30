# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class MultibrandHelpCentersController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_portals(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_portal(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_portal(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              brand_slug: params[:brand_slug],
              custom_domain: params[:custom_domain],
              locales: params[:locales],
              ssl_status: params.fetch(:ssl_status, 'provisioned'),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_portal(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              brand_slug: params[:brand_slug],
              custom_domain: params[:custom_domain],
              locales: params[:locales],
              ssl_status: params[:ssl_status]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_portal(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f69_service
        end
      end
    end
  end
end
