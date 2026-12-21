# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      # Controller for R21-F30 (R34 Neural OCR & R43 Attachment Ingestion).
      class NeuralOcrController < Api::V2::Chartwebprem::BaseController
        def index(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f30:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            limit = (params[:limit] || params['limit'] || 50).to_i
            jobs = service.list_jobs(tenant_id: principal.tenant_id, limit: limit)
            { status: 200, body: { feature_id: 'R21-F30', data: jobs } }
          end
          render_dispatch(result)
        end

        def show(id:, headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f30:read',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            job = service.get_job(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: { feature_id: 'R21-F30', data: job } }
          end
          render_dispatch(result)
        end

        def create(headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f30:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            idem_key = headers['Idempotency-Key'] || headers['idempotency-key']
            envelope = service.create_job(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              attachment_name: params[:attachment_name] || params['attachment_name'],
              confidence: params[:confidence] || params['confidence'],
              rows: params[:rows] || params['rows'] || [],
              boxes: params[:boxes] || params['boxes'] || [],
              idempotency_key: idem_key
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update(id:, headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f30:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            envelope = service.update_job(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: id,
              expected_version: params[:expected_version] || params['expected_version'],
              confidence: params[:confidence] || params['confidence'],
              rows: params.key?(:rows) ? params[:rows] : params['rows'],
              boxes: params.key?(:boxes) ? params[:boxes] : params['boxes']
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy(id:, headers: {}, params: {})
          result = dispatch_secured(
            headers: headers,
            required_permission: 'chartwebprem:f30:write',
            requested_tenant_id: params[:tenant_id] || params['tenant_id']
          ) do |principal|
            deleted = service.delete_job(tenant_id: principal.tenant_id, id: id)
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        private

        def service
          ::Chartwebprem::CompositionRoot.f30_service
        end
      end
    end
  end
end
