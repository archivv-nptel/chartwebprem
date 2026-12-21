# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # API v2 controller for R21-F28 LightRAG Multi-Hop Context Enrichment.
      class LightragGraphController < BaseController
        def index
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'rag.graph.read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.list_graphs(
              tenant_id: principal_tenant_id(principal),
              limit: params.fetch(:limit, 50)
            )
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'rag.graph.read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            graph = service.get_graph(tenant_id: principal_tenant_id(principal), id: params[:id])
            { status: 200, body: graph }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'rag.graph.write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.create_graph(
              tenant_id: principal_tenant_id(principal),
              actor_id: principal_actor_id(principal),
              graph_name: params[:graph_name],
              entities: params[:entities],
              edges: params[:edges],
              idempotency_key: request_headers['Idempotency-Key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'rag.graph.write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.update_graph(
              tenant_id: principal_tenant_id(principal),
              actor_id: principal_actor_id(principal),
              id: params[:id],
              expected_version: params[:expected_version],
              graph_name: params[:graph_name],
              entities: params[:entities],
              edges: params[:edges]
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'rag.graph.delete',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            outcome = service.delete_graph(tenant_id: principal_tenant_id(principal), id: params[:id])
            { status: 200, body: outcome }
          end
          render_dispatch(result)
        end

        def query_hops
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'rag.graph.read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            traversal = service.query_hops(
              tenant_id: principal_tenant_id(principal),
              id: params[:id],
              seed_entity: params[:seed_entity],
              max_hops: params.fetch(:max_hops, 2).to_i
            )
            { status: 200, body: traversal }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f28_service
        end

        def request_headers
          return request.headers.to_h if respond_to?(:request) && request && request.respond_to?(:headers)

          {}
        end

        def principal_tenant_id(principal)
          principal.is_a?(Hash) ? (principal[:tenant_id] || principal['tenant_id']) : principal.tenant_id
        end

        def principal_actor_id(principal)
          principal.is_a?(Hash) ? (principal[:actor_id] || principal['actor_id']) : principal.actor_id
        end
      end
    end
  end
end
