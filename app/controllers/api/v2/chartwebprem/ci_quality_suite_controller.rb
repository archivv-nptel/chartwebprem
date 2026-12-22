# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CiQualitySuiteController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_snapshots(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_snapshot(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_snapshot(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              suite_name: params[:suite_name],
              baseline_schema: params[:baseline_schema] || {},
              candidate_schema: params[:candidate_schema] || {},
              load_p95_ms: params[:load_p95_ms],
              max_p95_ms: params.fetch(:max_p95_ms, ::Chartwebprem::Batch3::F15CiQualitySuite::DEFAULT_MAX_P95_LATENCY_MS),
              idor_summary: params[:idor_summary],
              metadata: params[:metadata] || {},
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_snapshot(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              suite_name: params[:suite_name],
              baseline_schema: params[:baseline_schema],
              candidate_schema: params[:candidate_schema],
              load_p95_ms: params[:load_p95_ms],
              max_p95_ms: params[:max_p95_ms],
              status: params[:status] || 'active',
              metadata: params[:metadata]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_snapshot(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def evaluate_gate
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.evaluate_gate(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              suite_name: params.fetch(:suite_name, 'ci-gate'),
              baseline_schema: params[:baseline_schema] || {},
              candidate_schema: params[:candidate_schema] || {},
              tenant_ids: params[:tenant_ids] || [],
              load_p95_ms: params.fetch(:load_p95_ms, 0.0),
              max_p95_ms: params.fetch(:max_p95_ms, ::Chartwebprem::Batch3::F15CiQualitySuite::DEFAULT_MAX_P95_LATENCY_MS),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f15_service
        end
      end
    end
  end
end
