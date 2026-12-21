# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CrdtCollabController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_snapshots(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_snapshot(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_snapshot(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              document_id: params[:document_id],
              initial_ops: params[:initial_ops] || [],
              active_editors: params[:active_editors] || [],
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_snapshot(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              active_editors: params[:active_editors],
              status: params[:status] || 'active'
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_snapshot(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def apply_delta
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.apply_delta(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              ops: params[:ops] || [],
              active_editors: params[:active_editors] || []
            )
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f22_service
        end
      end
    end
  end
end
