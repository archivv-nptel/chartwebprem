# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class EmailEdgeController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_deliveries(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_delivery(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_delivery(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              sender_domain: params[:sender_domain],
              recipient_email: params[:recipient_email],
              conversation_id: params[:conversation_id],
              mta_sts_mode: params.fetch(:mta_sts_mode, 'enforce'),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_delivery(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              mta_sts_mode: params[:mta_sts_mode],
              status: params[:status]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_delivery(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def verify_reply
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.verify_inbound_reply(
              tenant_id: auth[:tenant_id],
              conversation_id: params[:conversation_id],
              reply_token: params[:reply_token]
            )
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f26_service
        end
      end
    end
  end
end
