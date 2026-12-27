# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class AutonomousNlExecutionController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_executions(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_execution(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_execution(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              mcp_tool: params[:mcp_tool],
              instruction: params[:instruction],
              refund_usd: params.fetch(:refund_usd, 0.0),
              human_approved: params.fetch(:human_approved, false),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_execution(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              human_approved: params[:human_approved]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_execution(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f80_service
        end
      end
    end
  end
end
