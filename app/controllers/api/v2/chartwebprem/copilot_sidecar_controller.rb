# frozen_string_literal: true

module Api
  module V2
    module Chartwebprem
      class CopilotSidecarController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_workflows(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_workflow(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_workflow(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              name: params[:name],
              nodes: params[:nodes],
              edges: params[:edges],
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_workflow(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              name: params[:name],
              nodes: params[:nodes],
              edges: params[:edges]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_workflow(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def stream
          dispatch_secured do |auth|
            response.headers['Content-Type'] = 'text/event-stream'
            { sse: service.checkpoint_stream(tenant_id: auth[:tenant_id], id: params[:id]) }
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f01_service
        end
      end
    end
  end
end
