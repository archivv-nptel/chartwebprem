# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F17 Postgres/Object-Store Partitioning & Backup endpoints.
      class StoragePartitionsController < BaseController
        def index(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:storage:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            items = f17_service.list_partition_plans(
              tenant_id: principal.tenant_id,
              limit: (params[:limit] || params['limit'] || 50).to_i
            )
            { status: 200, body: { feature_id: 'R21-F17', items: items } }
          end
          render_dispatch(result)
        end

        def show(id: nil, headers: request_headers, params: request_params)
          record_id = id || params[:id] || params['id']
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:storage:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            record = f17_service.get_partition_plan(tenant_id: principal.tenant_id, id: record_id)
            { status: 200, body: { feature_id: 'R21-F17', record: record } }
          end
          render_dispatch(result)
        end

        def create(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:storage:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = f17_service.create_partition_plan(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              table_name: params[:table_name] || params['table_name'],
              start_date: params[:start_date] || params['start_date'],
              periods: params[:periods] || params['periods'] || 3,
              granularity: params[:granularity] || params['granularity'] || 'monthly',
              shard_count: params[:shard_count] || params['shard_count'] || 16,
              retention_days: params[:retention_days] || params['retention_days'] || 30,
              object_store_prefix: params[:object_store_prefix] || params['object_store_prefix'],
              idempotency_key: idempotency_key(headers)
            )
            status = envelope[:degraded_mode] ? 503 : 201
            { status: status, body: envelope }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        def update(id: nil, headers: request_headers, params: request_params)
          record_id = id || params[:id] || params['id']
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:storage:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = f17_service.update_partition_plan(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: record_id,
              expected_version: params[:expected_version] || params['expected_version'],
              periods: params[:periods] || params['periods'],
              retention_days: params[:retention_days] || params['retention_days'],
              shard_count: params[:shard_count] || params['shard_count']
            )
            status = envelope[:degraded_mode] ? 503 : 200
            { status: status, body: envelope }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        def destroy(id: nil, headers: request_headers, params: request_params)
          record_id = id || params[:id] || params['id']
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:storage:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            outcome = f17_service.delete_partition_plan(tenant_id: principal.tenant_id, id: record_id)
            status = outcome[:degraded_mode] ? 503 : 200
            { status: status, body: outcome }
          end
          render_dispatch(result)
        end

        def backup_manifest(headers: request_headers, params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:storage:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = f17_service.record_backup_manifest(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              plan_id: params[:plan_id] || params['plan_id'],
              snapshot_uri: params[:snapshot_uri] || params['snapshot_uri'],
              payload_digest: params[:payload_digest] || params['payload_digest'],
              retention_days: params[:retention_days] || params['retention_days'],
              size_bytes: params[:size_bytes] || params['size_bytes'] || 0,
              idempotency_key: idempotency_key(headers)
            )
            status = envelope[:degraded_mode] ? 503 : 201
            { status: status, body: envelope }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        private

        def f17_service
          ::Chartwebprem::CompositionRoot.f17_service
        end

        def idempotency_key(headers)
          headers['Idempotency-Key'] || headers['idempotency-key']
        end

        def request_headers
          return {} unless respond_to?(:request) && request

          request.headers.to_h
        end

        def request_params
          return {} unless respond_to?(:params) && params

          params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
        end
      end
    end
  end
end
