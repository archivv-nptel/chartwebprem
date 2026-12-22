# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F09: R22 Authzed ReBAC & Tenant Isolation.
      class RebacTenantIsolationController < Api::V2::Chartwebprem::BaseController
        def index(headers: nil, params: nil)
          req_headers = headers || extract_headers
          req_params = params || extract_params
          result = dispatch_secured(
            headers: req_headers,
            required_permission: 'rebac.read',
            requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
          ) do |principal|
            policies = service.list_policies(
              tenant_id: principal.tenant_id,
              limit: (req_params[:limit] || req_params['limit'] || 50).to_i,
              requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id'],
              actor_id: principal.actor_id
            )
            { status: 200, body: { feature_id: 'R21-F09', policies: policies } }
          end
          render_dispatch(result)
        end

        def show(headers: nil, params: nil)
          req_headers = headers || extract_headers
          req_params = params || extract_params
          result = dispatch_secured(
            headers: req_headers,
            required_permission: 'rebac.read',
            requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
          ) do |principal|
            policy = service.get_policy(
              tenant_id: principal.tenant_id,
              id: req_params[:id] || req_params['id'],
              requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id'],
              actor_id: principal.actor_id
            )
            { status: 200, body: { feature_id: 'R21-F09', policy: policy } }
          end
          render_dispatch(result)
        end

        def create(headers: nil, params: nil)
          req_headers = headers || extract_headers
          req_params = params || extract_params
          result = dispatch_secured(
            headers: req_headers,
            required_permission: 'rebac.write',
            requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
          ) do |principal|
            envelope = service.create_policy(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              subject: req_params[:subject] || req_params['subject'],
              relation: req_params[:relation] || req_params['relation'],
              object_type: req_params[:object_type] || req_params['object_type'],
              object_id: req_params[:object_id] || req_params['object_id'],
              requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id'],
              idempotency_key: req_headers['Idempotency-Key'] || req_headers['idempotency-key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update(headers: nil, params: nil)
          req_headers = headers || extract_headers
          req_params = params || extract_params
          result = dispatch_secured(
            headers: req_headers,
            required_permission: 'rebac.write',
            requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
          ) do |principal|
            envelope = service.update_policy(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: req_params[:id] || req_params['id'],
              expected_version: req_params[:expected_version] || req_params['expected_version'],
              subject: req_params[:subject] || req_params['subject'],
              relation: req_params[:relation] || req_params['relation'],
              object_type: req_params[:object_type] || req_params['object_type'],
              object_id: req_params[:object_id] || req_params['object_id'],
              requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy(headers: nil, params: nil)
          req_headers = headers || extract_headers
          req_params = params || extract_params
          result = dispatch_secured(
            headers: req_headers,
            required_permission: 'rebac.write',
            requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
          ) do |principal|
            deleted = service.delete_policy(
              tenant_id: principal.tenant_id,
              id: req_params[:id] || req_params['id'],
              requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id'],
              actor_id: principal.actor_id
            )
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        def check(headers: nil, params: nil)
          req_headers = headers || extract_headers
          req_params = params || extract_params
          result = dispatch_secured(
            headers: req_headers,
            required_permission: 'rebac.check',
            requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
          ) do |principal|
            evaluation = service.check_permission(
              tenant_id: principal.tenant_id,
              subject: req_params[:subject] || req_params['subject'],
              relation: req_params[:relation] || req_params['relation'],
              object_type: req_params[:object_type] || req_params['object_type'],
              object_id: req_params[:object_id] || req_params['object_id'],
              requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id'],
              actor_id: principal.actor_id
            )
            { status: evaluation[:allowed] ? 200 : 403, body: evaluation }
          end
          render_dispatch(result)
        end

        def replay_outbox(headers: nil, params: nil)
          req_headers = headers || extract_headers
          req_params = params || extract_params
          result = dispatch_secured(
            headers: req_headers,
            required_permission: 'rebac.admin',
            requested_tenant_id: req_params[:tenant_id] || req_params['tenant_id']
          ) do |principal|
            replayed = service.replay_outbox(tenant_id: principal.tenant_id)
            { status: 200, body: replayed }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= if @repository
                         ::Chartwebprem::CompositionRoot.f09_service(repo: @repository)
                       else
                         ::Chartwebprem::CompositionRoot.f09_service
                       end
        end

        def extract_headers
          return {} unless respond_to?(:request) && request

          request.headers.to_h
        end

        def extract_params
          return {} unless respond_to?(:params) && params

          params.to_h
        end
      end
    end
  end
end
