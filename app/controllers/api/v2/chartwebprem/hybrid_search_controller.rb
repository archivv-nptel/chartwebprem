# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F14 Hybrid Lexical-Vector Search Adapter.
      class HybridSearchController < Api::V2::Chartwebprem::BaseController
        def index(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            limit = (params[:limit] || params['limit'] || 50).to_i
            checkpoints = service.list_checkpoints(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { feature_id: 'R21-F14', checkpoints: checkpoints } }
          end
          render_dispatch(result)
        end

        def show(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            checkpoint = service.get_checkpoint(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: { feature_id: 'R21-F14', checkpoint: checkpoint } }
          end
          render_dispatch(result)
        end

        def create(headers:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            idempotency_key = headers['Idempotency-Key'] || headers['idempotency-key']
            envelope = service.create_checkpoint(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              corpus_name: params[:corpus_name] || params['corpus_name'],
              documents: params[:documents] || params['documents'] || [],
              idempotency_key: idempotency_key
            )
            { status: 201, body: envelope }
          rescue ArgumentError => e
            error_response(400, 'validation_error', e.message)
          end
          render_dispatch(result)
        end

        def update(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = service.update_checkpoint(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: params[:expected_version] || params['expected_version'],
              corpus_name: params[:corpus_name] || params['corpus_name'],
              documents: params[:documents] || params['documents'] || [],
              status: params[:status] || params['status'] || 'active'
            )
            { status: 200, body: envelope }
          rescue ArgumentError => e
            error_response(400, 'validation_error', e.message)
          end
          render_dispatch(result)
        end

        def destroy(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            outcome = service.delete_checkpoint(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: outcome }
          end
          render_dispatch(result)
        end

        def query(headers:, id:, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            response_body = service.hybrid_search(
              tenant_id: principal.tenant_id,
              checkpoint_id: id,
              query: params[:query] || params['query'],
              query_vector: params[:query_vector] || params['query_vector'],
              top_k: params[:top_k] || params['top_k'] || 5
            )
            { status: 200, body: response_body }
          rescue ArgumentError => e
            error_response(400, 'validation_error', e.message)
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f14_service
        end
      end
    end
  end
end
