# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class VoiceEscalationController < BaseController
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
              mode: params[:mode],
              conversation_id: params[:conversation_id],
              candidates: params[:candidates] || [],
              allowed_bitmap: params[:allowed_bitmap],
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
              mode: params[:mode],
              status: params[:status] || 'active',
              candidates: params[:candidates] || [],
              allowed_bitmap: params[:allowed_bitmap]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_session(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def stream
          dispatch_secured do |auth|
            response.headers['Content-Type'] = 'text/event-stream'
            { sse: service.progress_stream(tenant_id: auth[:tenant_id], id: params[:id]) }
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f06_service
        end
      end
    end
  end
end
