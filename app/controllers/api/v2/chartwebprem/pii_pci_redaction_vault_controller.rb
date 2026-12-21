# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class PiiPciRedactionVaultController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_redactions(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_redaction(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_redaction(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              conversation_ref: params[:conversation_ref],
              raw_text: params[:raw_text],
              hipaa_vault_enabled: params.fetch(:hipaa_vault_enabled, true),
              allowlist_prefixes: params.fetch(:allowlist_prefixes, ['ORD-']),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_redaction(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              hipaa_vault_enabled: params[:hipaa_vault_enabled]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_redaction(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f71_service
        end
      end
    end
  end
end
