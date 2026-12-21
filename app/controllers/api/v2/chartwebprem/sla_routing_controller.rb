# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/batch1/f04_sla_routing'

module Api
  module V2
    module Chartwebprem
      # REST API controller for R21-F04 (SLA Timers & Escalation Routing).
      # Delegates authentication/RBAC/tenant isolation exclusively to BaseController#dispatch_secured.
      class SlaRoutingController < BaseController
        NO_STORE_HEADERS = { 'Cache-Control' => 'no-store' }.freeze

        def initialize(auth_guard: nil, repository: nil, signing_secret_provider: nil, service: nil)
          @service = service
          super(auth_guard: auth_guard, repository: repository, signing_secret_provider: signing_secret_provider)
        end

        def index(headers: {}, params: {})
          result = dispatch_secured(headers: headers, required_permission: 'read', requested_tenant_id: params['tenant_id']) do |principal|
            limit = (params['limit'] || 50).to_i
            policies = f04_service.list_policies(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, headers: NO_STORE_HEADERS, body: { policies: policies, count: policies.length } }
          end
          render_dispatch(result)
        end

        def show(id:, headers: {}, params: {})
          result = dispatch_secured(headers: headers, required_permission: 'read', requested_tenant_id: params['tenant_id']) do |principal|
            policy = f04_service.get_policy(tenant_id: principal.tenant_id, id: id)
            { status: 200, headers: NO_STORE_HEADERS, body: { policy: policy } }
          end
          render_dispatch(result)
        end

        def create(headers: {}, params: {})
          result = dispatch_secured(headers: headers, required_permission: 'write', requested_tenant_id: params['tenant_id']) do |principal|
            policy = f04_service.create_policy(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              params: params,
              idempotency_key: idempotency_key(headers)
            )
            { status: 201, headers: NO_STORE_HEADERS, body: { policy: policy } }
          end
          render_dispatch(result)
        end

        def update(id:, headers: {}, params: {})
          result = dispatch_secured(headers: headers, required_permission: 'write', requested_tenant_id: params['tenant_id']) do |principal|
            expected = params['expected_version'] || params[:expected_version]
            policy = f04_service.update_policy(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: expected,
              params: params
            )
            { status: 200, headers: NO_STORE_HEADERS, body: { policy: policy } }
          end
          render_dispatch(result)
        end

        def destroy(id:, headers: {}, params: {})
          result = dispatch_secured(headers: headers, required_permission: 'delete', requested_tenant_id: params['tenant_id']) do |principal|
            outcome = f04_service.delete_policy(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id
            )
            { status: 200, headers: NO_STORE_HEADERS, body: outcome }
          end
          render_dispatch(result)
        end

        def evaluate(headers: {}, params: {})
          result = dispatch_secured(headers: headers, required_permission: 'write', requested_tenant_id: params['tenant_id']) do |principal|
            evaluation = f04_service.evaluate_escalation(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              params: params,
              idempotency_key: idempotency_key(headers)
            )
            { status: 200, headers: NO_STORE_HEADERS, body: { evaluation: evaluation } }
          end
          render_dispatch(result)
        end

        private

        def f04_service
          @service || ::Chartwebprem::CompositionRoot.f04_service
        end

        def idempotency_key(headers)
          return nil unless headers.respond_to?(:each)

          headers.each do |key, value|
            norm = key.to_s.downcase.sub(/^http_/, '').tr('_', '-')
            return value.to_s.strip if norm == 'idempotency-key' && !value.to_s.strip.empty?
          end
          nil
        end
      end
    end
  end
end
