# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class SharedChannelHubController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_channels(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_channel(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_channel(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              platform: params[:platform],
              channel_id: params[:channel_id],
              org_id: params[:org_id],
              trigger_mode: params.fetch(:trigger_mode, 'emoji_reaction'),
              allowed_roles: params.fetch(:allowed_roles, %w[administrator agent]),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_channel(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              trigger_mode: params[:trigger_mode],
              allowed_roles: params[:allowed_roles]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_channel(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f47_service
        end
      end
    end
  end
end
