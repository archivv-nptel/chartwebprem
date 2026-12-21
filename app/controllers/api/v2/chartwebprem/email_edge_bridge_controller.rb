# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class EmailEdgeBridgeController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_emails(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_email(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.ingest_email(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              message_id: params[:message_id],
              sender_email: params[:sender_email],
              subject: params[:subject],
              in_reply_to: params[:in_reply_to],
              dmarc_pass: params.fetch(:dmarc_pass, true),
              dkim_pass: params.fetch(:dkim_pass, true),
              auto_submitted: params.fetch(:auto_submitted, 'no'),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_email(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              subject: params[:subject],
              dmarc_pass: params[:dmarc_pass],
              dkim_pass: params[:dkim_pass],
              auto_submitted: params[:auto_submitted]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_email(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f57_service
        end
      end
    end
  end
end
