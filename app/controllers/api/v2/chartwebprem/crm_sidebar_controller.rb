# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/batch1/f05_crm_sidebar'

module Api
  module V2
    module Chartwebprem
      # API v2 controller for R21-F05 (R26 CRM Account Context Sidebar).
      # Delegates authentication and tenant isolation strictly to BaseController#dispatch_secured.
      class CrmSidebarController < Api::V2::Chartwebprem::BaseController
        NO_STORE_HEADERS = { 'Cache-Control' => 'no-store', 'Pragma' => 'no-cache' }.freeze

        def index(headers: request_headers, params: request_params)
          result = dispatch_secured(headers: headers, required_permission: 'read') do |principal|
            data = service.list_profiles(tenant_id: principal.tenant_id, limit: params[:limit] || params['limit'] || 50)
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def show(headers: request_headers, params: request_params)
          result = dispatch_secured(headers: headers, required_permission: 'read') do |principal|
            decrypt = %w[true 1].include?((params[:decrypt] || params['decrypt']).to_s.downcase)
            data = service.get_profile(
              tenant_id: principal.tenant_id,
              id: params[:id] || params['id'],
              decrypt_sensitive: decrypt
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def create(headers: request_headers, params: request_params)
          result = dispatch_secured(headers: headers, required_permission: 'write') do |principal|
            data = service.create_profile(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              account_ref: params[:account_ref] || params['account_ref'],
              fields: params[:fields] || params['fields'] || {},
              rules: params[:rules] || params['rules'] || {},
              idempotency_key: idempotency_key_from(headers, params)
            )
            { status: 201, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def update(headers: request_headers, params: request_params)
          result = dispatch_secured(headers: headers, required_permission: 'write') do |principal|
            data = service.update_profile(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id] || params['id'],
              expected_version: params[:expected_version] || params['expected_version'],
              fields: params[:fields] || params['fields'],
              rules: params[:rules] || params['rules'],
              status: params[:status] || params['status']
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def destroy(headers: request_headers, params: request_params)
          result = dispatch_secured(headers: headers, required_permission: 'delete') do |principal|
            data = service.delete_profile(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id] || params['id']
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def evaluate(headers: request_headers, params: request_params)
          result = dispatch_secured(headers: headers, required_permission: 'read') do |principal|
            data = service.evaluate_rules(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id] || params['id'],
              context: params[:context] || params['context'] || {}
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def audit_chain(headers: request_headers, params: request_params)
          _ = params
          result = dispatch_secured(headers: headers, required_permission: 'read') do |principal|
            data = service.verify_audit_chain(tenant_id: principal.tenant_id)
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        private

        def service
          ::Chartwebprem::CompositionRoot.f05_service
        end

        def idempotency_key_from(headers, params)
          normalized = (headers || {}).transform_keys { |k| k.to_s.downcase.sub(/^http_/, '').tr('_', '-') }
          normalized['idempotency-key'] || params[:idempotency_key] || params['idempotency_key']
        end

        def request_headers
          return request.headers.to_h if respond_to?(:request) && request.respond_to?(:headers)

          {}
        end

        def request_params
          return params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params if respond_to?(:params)

          {}
        end
      end
    end
  end
end
