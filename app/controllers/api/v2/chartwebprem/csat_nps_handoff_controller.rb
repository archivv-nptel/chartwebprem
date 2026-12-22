# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # REST + SSE API controller for R21-F07 (CSAT/NPS Handoff to R22 Surveys).
      class CsatNpsHandoffController < Api::V2::Chartwebprem::BaseController
        def initialize(auth_guard: nil, repository: nil, signing_secret_provider: nil, service: nil)
          super(
            auth_guard: auth_guard,
            repository: repository,
            signing_secret_provider: signing_secret_provider
          )
          @service = service
        end

        def index(headers: {}, requested_tenant_id: nil, limit: 50)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f07:read',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            handoffs = f07_service.list_handoffs(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { handoffs: handoffs, count: handoffs.length } }
          end
          render_dispatch(result)
        end

        def show(id:, headers: {}, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f07:read',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            handoff = f07_service.get_handoff(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: { record: handoff } }
          end
          render_dispatch(result)
        end

        def create(params:, headers: {}, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f07:write',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            idempotency_key = headers['Idempotency-Key'] || headers['idempotency-key']
            response = f07_service.create_handoff(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              survey_type: param_fetch(params, :survey_type),
              score: param_fetch(params, :score),
              conversation_id: param_fetch(params, :conversation_id),
              target: param_fetch(params, :target) || 'r22_surveys_primary',
              comment: param_fetch(params, :comment),
              metadata: param_fetch(params, :metadata) || {},
              idempotency_key: idempotency_key,
              signing_secret: optional_signing_secret
            )
            { status: 201, body: response }
          rescue ArgumentError => e
            raise ::Chartwebprem::RuntimePrimitives::ValidationError, e.message
          end
          render_dispatch(result)
        end

        def update(id:, params:, headers: {}, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f07:write',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            response = f07_service.update_handoff(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: param_fetch(params, :expected_version),
              target: param_fetch(params, :target),
              status: param_fetch(params, :status),
              score: param_fetch(params, :score),
              comment: param_fetch(params, :comment),
              metadata: param_fetch(params, :metadata),
              attempt: param_fetch(params, :attempt),
              signing_secret: optional_signing_secret
            )
            { status: 200, body: response }
          rescue ArgumentError => e
            raise ::Chartwebprem::RuntimePrimitives::ValidationError, e.message
          end
          render_dispatch(result)
        end

        def destroy(id:, headers: {}, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f07:write',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            deleted = f07_service.delete_handoff(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        def dispatch_survey(id:, params: {}, headers: {}, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f07:write',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            response = f07_service.dispatch_handoff(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              target: param_fetch(params, :target),
              simulate_failure: param_fetch(params, :simulate_failure) ? true : false,
              signing_secret: optional_signing_secret
            )
            { status: 200, body: response }
          rescue ArgumentError => e
            raise ::Chartwebprem::RuntimePrimitives::ValidationError, e.message
          end
          render_dispatch(result)
        end

        def stream(id:, headers: {}, requested_tenant_id: nil)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f07:read',
            requested_tenant_id: requested_tenant_id
          ) do |principal|
            sse_body = f07_service.progress_stream(tenant_id: principal.tenant_id, id: id)
            {
              status: 200,
              headers: { 'Content-Type' => 'text/event-stream', 'Cache-Control' => 'no-cache' },
              body: sse_body
            }
          end
          render_dispatch(result)
        end

        private

        def f07_service
          @service ||= ::Chartwebprem::CompositionRoot.f07_service
        end

        def optional_signing_secret
          return nil unless @signing_secret_provider || !ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s.empty?

          signing_secret!
        end

        def param_fetch(params, key)
          return nil unless params.is_a?(Hash)

          params.key?(key) ? params[key] : params[key.to_s]
        end
      end
    end
  end
end
