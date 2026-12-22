# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class TroubleshooterTreesController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_trees(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_tree(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_tree(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              tree_name: params[:tree_name],
              nodes: params[:nodes],
              edges: params.fetch(:edges, []),
              dead_end_handoff_enabled: params.fetch(:dead_end_handoff_enabled, true),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_tree(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              nodes: params[:nodes],
              edges: params[:edges],
              dead_end_handoff_enabled: params[:dead_end_handoff_enabled]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_tree(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f70_service
        end
      end
    end
  end
end
