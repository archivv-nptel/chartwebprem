# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class SocialDmBridgeController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_escalations(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_escalation(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_escalation(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              platform: params[:platform],
              social_handle: params[:social_handle],
              post_excerpt: params[:post_excerpt],
              intent_class: params.fetch(:intent_class, 'support'),
              thread_lock_owner: params.fetch(:thread_lock_owner, 'r21_support'),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_escalation(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              thread_lock_owner: params[:thread_lock_owner],
              intent_class: params[:intent_class]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_escalation(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f56_service
        end
      end
    end
  end
end
