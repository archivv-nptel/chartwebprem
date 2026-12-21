# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class VoiceTtsController < BaseController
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
              locale: params[:locale],
              codec: params[:codec],
              text: params[:text],
              energy_frames: params.fetch(:energy_frames, []),
              vad_threshold: params.fetch(:vad_threshold, 0.35),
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
              locale: params[:locale],
              codec: params[:codec],
              text: params[:text],
              energy_frames: params[:energy_frames],
              vad_threshold: params.fetch(:vad_threshold, 0.35)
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
          @service ||= ::Chartwebprem::CompositionRoot.f29_service
        end
      end
    end
  end
end
