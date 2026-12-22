# frozen_string_literal: true

require_relative '../../../../../lib/chartwebprem/composition_root'
require_relative '../../../../../lib/chartwebprem/runtime_primitives'

module Api
  module V2
    module Chartwebprem
      # Shared fail-closed base controller for all /api/v2/chartwebprem/* endpoints.
      # Works both inside Rails (inheriting ActionController::API when defined) and in standalone
      # rack/unit controller verification harnesses.
      BaseParent = defined?(ActionController::API) ? ActionController::API : Object

      class BaseController < BaseParent
        def initialize(auth_guard: nil, repository: nil, signing_secret_provider: nil)
          @auth_guard = auth_guard
          @repository = repository
          @signing_secret_provider = signing_secret_provider
          super() if defined?(ActionController::API)
        end

        def dispatch_secured(headers:, required_permission:, requested_tenant_id: nil)
          guard = @auth_guard || ::Chartwebprem::CompositionRoot.build_auth_guard
          auth = guard.authenticate(
            headers: headers,
            required_permission: required_permission,
            requested_tenant_id: requested_tenant_id
          )
          unless auth.ok
            return {
              status: auth.status,
              headers: auth.headers,
              body: { error: auth.error_code, message: auth.message }
            }
          end

          result, latency_ms = ::Chartwebprem::RuntimePrimitives.measure_ms do
            yield(auth.principal)
          end
          status = result.fetch(:status, 200)
          body = result.fetch(:body)
          body = body.merge(server_latency_ms: latency_ms) if body.is_a?(Hash)
          {
            status: status,
            headers: auth.headers.merge(result.fetch(:headers, {})),
            body: body
          }
        rescue ::Chartwebprem::RuntimePrimitives::ValidationError => e
          error_response(400, 'validation_error', e.message)
        rescue ::Chartwebprem::RuntimePrimitives::ForbiddenError => e
          error_response(403, 'forbidden', e.message)
        rescue ::Chartwebprem::RuntimePrimitives::NotFoundError => e
          error_response(404, 'not_found', e.message)
        rescue ::Chartwebprem::RuntimePrimitives::ConflictError => e
          error_response(409, 'conflict', e.message)
        rescue ::Chartwebprem::RuntimePrimitives::RateLimitError => e
          error_response(429, 'rate_limited', e.message)
        rescue ::Chartwebprem::RuntimePrimitives::CircuitOpenError => e
          error_response(503, 'circuit_open', e.message)
        end

        private

        def error_response(status, code, message)
          {
            status: status,
            headers: { 'Cache-Control' => 'no-store', 'Pragma' => 'no-cache' },
            body: { error: code, message: message }
          }
        end

        def signing_secret!
          provider = @signing_secret_provider || -> { ::Chartwebprem::CompositionRoot.signing_secret! }
          secret = provider.call.to_s
          raise ArgumentError, 'CHARTWEBPREM_SIGNING_SECRET must be at least 32 bytes' if secret.bytesize < 32

          secret
        end

        def render_dispatch(result)
          result[:headers].each { |k, v| response.set_header(k, v) } if respond_to?(:response) && response
          if respond_to?(:render)
            render json: result[:body], status: result[:status]
          else
            result
          end
        end
      end
    end
  end
end
