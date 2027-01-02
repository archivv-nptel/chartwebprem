# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class FederationMarketplaceController < BaseController
        def index
          dispatch_secured(headers: request.headers, required_permission: 'read', requested_tenant_id: params[:tenant_id]) do |principal|
            {
              status: 200,
              body: { items: service.list_links(tenant_id: principal.tenant_id, limit: params.fetch(:limit, 50)) }
            }
          end
        end

        def show
          dispatch_secured(headers: request.headers, required_permission: 'read', requested_tenant_id: params[:tenant_id]) do |principal|
            {
              status: 200,
              body: service.get_link(tenant_id: principal.tenant_id, id: params[:id])
            }
          end
        end

        def create
          dispatch_secured(headers: request.headers, required_permission: 'write', requested_tenant_id: params[:tenant_id]) do |principal|
            result = service.create_link(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              peer_org_id: params[:peer_org_id],
              local_capabilities: params[:local_capabilities],
              peer_capabilities: params[:peer_capabilities],
              status: params.fetch(:status, 'active'),
              idempotency_key: request.headers['Idempotency-Key']
            )
            { status: 201, body: result }
          end
        end

        def update
          dispatch_secured(headers: request.headers, required_permission: 'write', requested_tenant_id: params[:tenant_id]) do |principal|
            result = service.update_link(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id],
              expected_version: params[:expected_version],
              local_capabilities: params[:local_capabilities],
              peer_capabilities: params[:peer_capabilities],
              status: params[:status]
            )
            { status: 200, body: result }
          end
        end

        def destroy
          dispatch_secured(headers: request.headers, required_permission: 'delete', requested_tenant_id: params[:tenant_id]) do |principal|
            {
              status: 200,
              body: service.delete_link(tenant_id: principal.tenant_id, id: params[:id])
            }
          end
        end

        def verify_handshake
          dispatch_secured(headers: request.headers, required_permission: 'write', requested_tenant_id: params[:tenant_id]) do |principal|
            result = service.verify_handshake(
              tenant_id: principal.tenant_id,
              peer_org_id: params[:peer_org_id],
              negotiated_capabilities: params[:negotiated_capabilities],
              attestation: params[:attestation]
            )
            { status: 200, body: result }
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f37_service
        end
      end
    end
  end
end
