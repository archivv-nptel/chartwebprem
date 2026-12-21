# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class QbrPdfGeneratorController < Api::V2::Chartwebprem::BaseController
        def index
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.list_reports(tenant_id: principal.tenant_id, limit: params.fetch(:limit, 50))
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            report = service.get_report(tenant_id: principal.tenant_id, id: params[:id])
            { status: 200, body: report }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            created = service.create_report(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              account_name: params[:account_name],
              quarter: params[:quarter],
              sla_attainment_pct: params[:sla_attainment_pct],
              csat_score: params[:csat_score],
              idempotency_key: header_value('Idempotency-Key')
            )
            { status: 201, body: created }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            updated = service.update_report(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id],
              expected_version: params[:expected_version],
              account_name: params[:account_name],
              quarter: params[:quarter],
              sla_attainment_pct: params[:sla_attainment_pct],
              csat_score: params[:csat_score]
            )
            { status: 200, body: updated }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(
            headers: request_headers,
            required_permission: 'delete',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            deleted = service.delete_report(tenant_id: principal.tenant_id, id: params[:id])
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f76_service
        end

        def request_headers
          return {} unless respond_to?(:request) && request.respond_to?(:headers)

          request.headers
        end

        def header_value(name)
          headers = request_headers
          return headers[name] if headers.respond_to?(:[])

          nil
        end
      end
    end
  end
end
