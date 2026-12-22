# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class VoiceWarmHandoffController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_handoffs(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_handoff(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_handoff(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              call_session_id: params[:call_session_id],
              target_agent_id: params[:target_agent_id],
              live_call_summary: params[:live_call_summary],
              recording_consent_chime_played: params[:recording_consent_chime_played],
              transport: params.fetch(:transport, 'webrtc'),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_handoff(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              target_agent_id: params[:target_agent_id],
              live_call_summary: params[:live_call_summary],
              transport: params[:transport],
              recording_consent_chime_played: params[:recording_consent_chime_played]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_handoff(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f59_service
        end
      end
    end
  end
end
