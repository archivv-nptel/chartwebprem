# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class E2eeVaultController < BaseController
        def index
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'vault:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.list_secrets(tenant_id: principal[:tenant_id], limit: params.fetch(:limit, 50))
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'vault:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            record = service.get_secret_metadata(tenant_id: principal[:tenant_id], id: params[:id])
            { status: 200, body: record }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'vault:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.create_secret(
              tenant_id: principal[:tenant_id],
              actor_id: principal[:actor_id],
              secret_name: params[:secret_name],
              plaintext: params[:plaintext],
              allowed_actors: params[:allowed_actors] || [],
              idempotency_key: request_headers['Idempotency-Key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'vault:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.update_secret(
              tenant_id: principal[:tenant_id],
              actor_id: principal[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              plaintext: params[:plaintext],
              allowed_actors: params[:allowed_actors]
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'vault:delete',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            outcome = service.delete_secret(tenant_id: principal[:tenant_id], id: params[:id])
            { status: 200, body: outcome }
          end
          render_dispatch(result)
        end

        def decrypt
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'vault:decrypt',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            decrypted = service.decrypt_secret(
              tenant_id: principal[:tenant_id],
              actor_id: principal[:actor_id],
              id: params[:id]
            )
            { status: 200, body: decrypted }
          end
          render_dispatch(result)
        end

        private

        def request_headers
          return {} unless respond_to?(:request) && request

          request.headers.to_h
        end

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f18_service
        end
      end
    end
  end
end
