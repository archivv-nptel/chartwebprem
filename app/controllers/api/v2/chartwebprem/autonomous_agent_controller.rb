# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F35: Self-Optimizing Autonomous Domain Agent v2.
      class AutonomousAgentController < Api::V2::Chartwebprem::BaseController
        def index(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            limit = (params[:limit] || params['limit'] || 50).to_i
            runs = service.list_runs(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { feature_id: 'R21-F35', runs: runs } }
          end
          render_dispatch(result)
        end

        def show(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            run = service.get_run(tenant_id: principal.tenant_id, id: params[:id] || params['id'])
            { status: 200, body: { feature_id: 'R21-F35', run: run } }
          end
          render_dispatch(result)
        end

        def create(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            idempotency_key = extract_header(headers, 'Idempotency-Key')
            payload = service.create_run(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              goal: params[:goal] || params['goal'],
              steps: params[:steps] || params['steps'],
              edges: params[:edges] || params['edges'] || [],
              execution_mode: params[:execution_mode] || params['execution_mode'] || 'autonomous',
              idempotency_key: idempotency_key
            )
            { status: 201, body: payload }
          rescue ArgumentError => e
            raise ::Chartwebprem::RuntimePrimitives::ValidationError, e.message
          end
          render_dispatch(result)
        end

        def update(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            payload = service.update_run(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id] || params['id'],
              expected_version: params[:expected_version] || params['expected_version'],
              execution_mode: params[:execution_mode] || params['execution_mode'],
              status: params[:status] || params['status'],
              steps: params[:steps] || params['steps'],
              edges: params[:edges] || params['edges']
            )
            { status: 200, body: payload }
          rescue ArgumentError => e
            raise ::Chartwebprem::RuntimePrimitives::ValidationError, e.message
          end
          render_dispatch(result)
        end

        def destroy(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            payload = service.delete_run(
              tenant_id: principal.tenant_id,
              id: params[:id] || params['id']
            )
            { status: 200, body: payload }
          end
          render_dispatch(result)
        end

        private

        def service
          ::Chartwebprem::CompositionRoot.f35_service
        end

        def request_headers
          respond_to?(:request) && request ? request.headers.to_h : {}
        end

        def request_params
          respond_to?(:params) ? params : {}
        end

        def extract_header(headers, name)
          target = name.downcase
          entry = headers.find { |k, _v| k.to_s.downcase == target }
          entry ? entry[1] : nil
        end
      end
    end
  end
end
