# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class OutageBannerDeflectionController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_banners(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_banner(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_banner(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              incident_key: params[:incident_key],
              org_scope: params[:org_scope],
              severity: params[:severity],
              banner_message: params[:banner_message],
              admin_confirmed: params.fetch(:admin_confirmed, false),
              deflected_ticket_count: params.fetch(:deflected_ticket_count, 0),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_banner(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              severity: params[:severity],
              banner_message: params[:banner_message],
              admin_confirmed: params[:admin_confirmed],
              deflected_ticket_count: params[:deflected_ticket_count]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_banner(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f58_service
        end
      end
    end
  end
end
