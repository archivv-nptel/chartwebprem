# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class FrustrationGateController < Api::V2::Chartwebprem::BaseController
        def index
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'frustration_gate:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.list_gates(tenant_id: principal.tenant_id, limit: params.fetch(:limit, 50))
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'frustration_gate:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            gate = service.get_gate(tenant_id: principal.tenant_id, id: params[:id])
            { status: 200, body: gate }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'frustration_gate:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.evaluate_ticket(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              ticket_id: params[:ticket_id],
              frustration_score: params[:frustration_score],
              ai_loop_count: params.fetch(:ai_loop_count, 0),
              vip_account: params.fetch(:vip_account, false),
              threshold: params.fetch(:threshold, ::Chartwebprem::Batch9::F43FrustrationGate::DEFAULT_THRESHOLD),
              max_loops: params.fetch(:max_loops, ::Chartwebprem::Batch9::F43FrustrationGate::DEFAULT_MAX_LOOPS),
              idempotency_key: request_headers['Idempotency-Key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'frustration_gate:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.update_gate(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id],
              expected_version: params[:expected_version],
              frustration_score: params[:frustration_score],
              ai_loop_count: params[:ai_loop_count],
              vip_account: params[:vip_account],
              threshold: params[:threshold],
              max_loops: params[:max_loops]
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'frustration_gate:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            deleted = service.delete_gate(tenant_id: principal.tenant_id, id: params[:id])
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f43_service
        end

        def request_headers
          respond_to?(:request) && request ? request.headers : {}
        end
      end
    end
  end
end
