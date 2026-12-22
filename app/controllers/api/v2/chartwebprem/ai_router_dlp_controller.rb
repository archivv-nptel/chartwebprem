# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F10 (R38 Unified AI Router & DLP Guardrails).
      class AiRouterDlpController < BaseController
        def index(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            service = build_service
            policies = service.list_route_policies(
              tenant_id: principal.tenant_id,
              limit: params[:limit] || params['limit'] || 50
            )
            { status: 200, body: { feature_id: 'R21-F10', policies: policies } }
          end
          render_dispatch(result)
        end

        def show(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            service = build_service
            policy = service.get_route_policy(
              tenant_id: principal.tenant_id,
              id: params[:id] || params['id']
            )
            { status: 200, body: { feature_id: 'R21-F10', policy: policy } }
          end
          render_dispatch(result)
        end

        def create(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            service = build_service
            envelope = service.create_route_policy(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              name: params[:name] || params['name'],
              candidates: params[:candidates] || params['candidates'],
              max_cost_per_1k: params[:max_cost_per_1k] || params['max_cost_per_1k'],
              max_latency_ms: params[:max_latency_ms] || params['max_latency_ms'],
              min_quality: params[:min_quality] || params['min_quality'],
              dlp_mode: params[:dlp_mode] || params['dlp_mode'] || 'redact',
              idempotency_key: headers['Idempotency-Key'] || headers['idempotency-key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            service = build_service
            envelope = service.update_route_policy(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id] || params['id'],
              expected_version: params[:expected_version] || params['expected_version'],
              name: params[:name] || params['name'],
              candidates: params[:candidates] || params['candidates'],
              max_cost_per_1k: params[:max_cost_per_1k] || params['max_cost_per_1k'],
              max_latency_ms: params[:max_latency_ms] || params['max_latency_ms'],
              min_quality: params[:min_quality] || params['min_quality'],
              dlp_mode: params[:dlp_mode] || params['dlp_mode'] || 'redact'
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            service = build_service
            deleted = service.delete_route_policy(
              tenant_id: principal.tenant_id,
              id: params[:id] || params['id']
            )
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        def route_request(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            service = build_service
            envelope = service.route_request(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              prompt: params[:prompt] || params['prompt'],
              policy_id: params[:policy_id] || params['policy_id'],
              candidates: params[:candidates] || params['candidates'],
              max_cost_per_1k: params[:max_cost_per_1k] || params['max_cost_per_1k'],
              max_latency_ms: params[:max_latency_ms] || params['max_latency_ms'],
              min_quality: params[:min_quality] || params['min_quality'],
              dlp_mode: params[:dlp_mode] || params['dlp_mode'],
              idempotency_key: headers['Idempotency-Key'] || headers['idempotency-key']
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        private

        def build_service
          ::Chartwebprem::CompositionRoot.f10_service
        end
      end
    end
  end
end
