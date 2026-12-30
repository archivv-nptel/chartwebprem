# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CobrowseSessionReplayController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_sessions(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_session(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_session(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              conversation_id: params[:conversation_id],
              r07_replay_url: params[:r07_replay_url],
              customer_permission_granted: params[:customer_permission_granted],
              console_error_summary: params.fetch(:console_error_summary, ''),
              masked_selectors: params.fetch(:masked_selectors, []),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_session(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              console_error_summary: params[:console_error_summary],
              masked_selectors: params[:masked_selectors]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_session(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f61_service
        end
      end
    end
  end
end
