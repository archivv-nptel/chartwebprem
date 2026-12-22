# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CustomerPortalController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_portals(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            if params[:requester_org_id]
              service.get_portal_for_org(
                tenant_id: auth[:tenant_id],
                id: params[:id],
                requester_org_id: params[:requester_org_id]
              )
            else
              service.get_portal(tenant_id: auth[:tenant_id], id: params[:id])
            end
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_portal(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              org_id: params[:org_id],
              portal_slug: params[:portal_slug],
              org_role: params[:org_role],
              sso_required: params.fetch(:sso_required, true),
              shared_ticket_ids: params.fetch(:shared_ticket_ids, []),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_portal(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              portal_slug: params[:portal_slug],
              org_role: params[:org_role],
              sso_required: params[:sso_required],
              shared_ticket_ids: params[:shared_ticket_ids]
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
          @service ||= ::Chartwebprem::CompositionRoot.f50_service
        end
      end
    end
  end
end
