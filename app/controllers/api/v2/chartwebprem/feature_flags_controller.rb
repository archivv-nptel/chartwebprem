# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # R21-F25 API controller for Feature Flags & Controlled Rollout SDK.
      class FeatureFlagsController < Api::V2::Chartwebprem::BaseController
        def index(headers: request_headers, query_params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read:flags',
            requested_tenant_id: query_params[:tenant_id] || query_params['tenant_id']
          ) do |principal|
            limit = (query_params[:limit] || query_params['limit'] || 50).to_i
            flags = f25_service.list_flags(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { feature_id: 'R21-F25', items: flags, count: flags.length } }
          end
          render_dispatch(result)
        end

        def show(headers: request_headers, path_params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read:flags',
            requested_tenant_id: path_params[:tenant_id] || path_params['tenant_id']
          ) do |principal|
            flag_id = path_params[:id] || path_params['id']
            record = f25_service.get_flag(tenant_id: principal.tenant_id, id: flag_id)
            { status: 200, body: { feature_id: 'R21-F25', record: record } }
          end
          render_dispatch(result)
        end

        def create(headers: request_headers, body_params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write:flags',
            requested_tenant_id: body_params[:tenant_id] || body_params['tenant_id']
          ) do |principal|
            envelope = f25_service.create_flag(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              flag_key: body_params[:flag_key] || body_params['flag_key'],
              rollout_pct: body_params[:rollout_pct] || body_params['rollout_pct'],
              variants: body_params[:variants] || body_params['variants'],
              allowlist: body_params[:allowlist] || body_params['allowlist'] || [],
              kill_switch: fetch_boolean(body_params, :kill_switch, default: false),
              default_variant: body_params[:default_variant] || body_params['default_variant'] || 'control',
              idempotency_key: header_value(headers, 'Idempotency-Key')
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        def update(headers: request_headers, path_params: request_params, body_params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write:flags',
            requested_tenant_id: body_params[:tenant_id] || body_params['tenant_id']
          ) do |principal|
            flag_id = path_params[:id] || path_params['id']
            envelope = f25_service.update_flag(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: flag_id,
              expected_version: body_params[:expected_version] || body_params['expected_version'],
              rollout_pct: param_or_nil(body_params, :rollout_pct),
              variants: param_or_nil(body_params, :variants),
              allowlist: param_or_nil(body_params, :allowlist),
              kill_switch: param_or_nil(body_params, :kill_switch),
              default_variant: param_or_nil(body_params, :default_variant),
              status: body_params[:status] || body_params['status'] || 'active'
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        def destroy(headers: request_headers, path_params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'write:flags',
            requested_tenant_id: path_params[:tenant_id] || path_params['tenant_id']
          ) do |principal|
            flag_id = path_params[:id] || path_params['id']
            outcome = f25_service.delete_flag(tenant_id: principal.tenant_id, id: flag_id)
            { status: 200, body: outcome }
          end
          render_dispatch(result)
        end

        def evaluate(headers: request_headers, path_params: request_params, body_params: request_params)
          result = dispatch_secured(
            headers: headers,
            required_permission: 'read:flags',
            requested_tenant_id: body_params[:tenant_id] || body_params['tenant_id']
          ) do |principal|
            flag_id = path_params[:id] || path_params['id']
            subject_id = body_params[:subject_id] || body_params['subject_id']
            outcome = f25_service.evaluate_flag(
              tenant_id: principal.tenant_id,
              id: flag_id,
              subject_id: subject_id
            )
            { status: 200, body: outcome }
          end
          render_dispatch(result)
        rescue ArgumentError => e
          render_dispatch(error_response(400, 'validation_error', e.message))
        end

        private

        def f25_service
          ::Chartwebprem::CompositionRoot.f25_service
        end

        def request_headers
          respond_to?(:request) && request ? request.headers.to_h : {}
        end

        def request_params
          respond_to?(:params) && params ? params.to_unsafe_h : {}
        end

        def header_value(headers, target)
          headers[target] || headers[target.downcase] || headers["HTTP_#{target.upcase.tr('-', '_')}"]
        end

        def param_or_nil(hash, key)
          return hash[key] if hash.key?(key)
          return hash[key.to_s] if hash.key?(key.to_s)

          nil
        end

        def fetch_boolean(hash, key, default:)
          val = param_or_nil(hash, key)
          return default if val.nil?

          val == true || val.to_s == 'true'
        end
      end
    end
  end
end
