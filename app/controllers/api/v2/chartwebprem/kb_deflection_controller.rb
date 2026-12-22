# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/batch1/f03_kb_deflection'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F03 Knowledge-Base Autonomous Deflection API endpoints.
      # Delegates auth/RBAC/tenant isolation to BaseController#dispatch_secured.
      class KbDeflectionController < BaseController
        NO_STORE_HEADERS = { 'Cache-Control' => 'no-store' }.freeze

        def initialize(auth_guard: nil, repository: nil, signing_secret_provider: nil, service: nil)
          @service = service
          super(auth_guard: auth_guard, repository: repository, signing_secret_provider: signing_secret_provider)
        end

        def index(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers, required_permission: 'read',
            requested_tenant_id: param_val(params, :tenant_id)
          ) do |principal|
            data = resolve_service.list_articles(
              tenant_id: principal.tenant_id, limit: (param_val(params, :limit) || 50).to_i
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def show(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers, required_permission: 'read',
            requested_tenant_id: param_val(params, :tenant_id)
          ) do |principal|
            data = resolve_service.get_article(tenant_id: principal.tenant_id, id: param_val(params, :id))
            { status: 200, headers: NO_STORE_HEADERS, body: { article: data } }
          end
          render_dispatch(result)
        end

        def create(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers, required_permission: 'write',
            requested_tenant_id: param_val(params, :tenant_id)
          ) do |principal|
            data = resolve_service.create_article(
              tenant_id: principal.tenant_id, actor_id: principal.actor_id,
              title: param_val(params, :title), body: param_val(params, :body),
              tags: param_val(params, :tags) || [], rules: param_val(params, :rules) || [],
              node_id: param_val(params, :node_id) || 'primary',
              idempotency_key: extract_idempotency_key(headers)
            )
            { status: 201, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def update(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers, required_permission: 'write',
            requested_tenant_id: param_val(params, :tenant_id)
          ) do |principal|
            data = dispatch_update(principal, params)
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def destroy(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers, required_permission: 'delete',
            requested_tenant_id: param_val(params, :tenant_id)
          ) do |principal|
            data = resolve_service.delete_article(
              tenant_id: principal.tenant_id, actor_id: principal.actor_id, id: param_val(params, :id)
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def deflect(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers, required_permission: 'read',
            requested_tenant_id: param_val(params, :tenant_id)
          ) do |principal|
            threshold = param_val(params, :min_confidence) ||
                        ::Chartwebprem::Batch1::F03KbDeflection::DEFAULT_MIN_CONFIDENCE
            data = resolve_service.deflect_query(
              tenant_id: principal.tenant_id, actor_id: principal.actor_id,
              query: param_val(params, :query), min_confidence: threshold
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        def compact(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers, required_permission: 'write',
            requested_tenant_id: param_val(params, :tenant_id)
          ) do |principal|
            data = resolve_service.compact_snapshot(
              tenant_id: principal.tenant_id, actor_id: principal.actor_id,
              id: param_val(params, :id), expected_version: param_val(params, :expected_version)
            )
            { status: 200, headers: NO_STORE_HEADERS, body: data }
          end
          render_dispatch(result)
        end

        private

        def resolve_service
          @service ||= ::Chartwebprem::CompositionRoot.f03_service
        end

        def dispatch_update(principal, params)
          delta = param_val(params, :delta)
          if delta.is_a?(Hash)
            resolve_service.reconcile_delta(
              tenant_id: principal.tenant_id, actor_id: principal.actor_id,
              id: param_val(params, :id), expected_version: param_val(params, :expected_version),
              delta: delta
            )
          else
            resolve_service.update_article(
              tenant_id: principal.tenant_id, actor_id: principal.actor_id,
              id: param_val(params, :id), expected_version: param_val(params, :expected_version),
              **update_attrs(params)
            )
          end
        end

        def update_attrs(params)
          attrs = {}
          %i[title body tags rules node_id lamport_clock vector_clock].each do |key|
            val = param_val(params, key)
            attrs[key] = val unless val.nil?
          end
          attrs
        end

        def param_val(params, key)
          params[key] || params[key.to_s]
        end

        def extract_idempotency_key(headers)
          return nil unless headers.respond_to?(:each)

          headers.each do |k, v|
            norm = k.to_s.downcase.sub(/^http_/, '').tr('_', '-')
            return v.to_s.strip if norm == 'idempotency-key' && !v.to_s.strip.empty?
          end
          nil
        end

        def request_headers
          respond_to?(:request) && request ? request.headers : {}
        end

        def request_params
          respond_to?(:params) ? params : {}
        end
      end
    end
  end
end
