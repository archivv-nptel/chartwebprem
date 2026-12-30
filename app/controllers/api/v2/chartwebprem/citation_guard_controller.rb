# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class CitationGuardController < BaseController
        def index
          dispatch_secured(headers: request_headers, required_permission: 'chartwebprem:read') do |principal|
            {
              status: 200,
              body: { items: service.list_replies(tenant_id: principal.tenant_id, limit: params.fetch(:limit, 50)) }
            }
          end
        end

        def show
          dispatch_secured(headers: request_headers, required_permission: 'chartwebprem:read') do |principal|
            {
              status: 200,
              body: service.get_reply(tenant_id: principal.tenant_id, id: params[:id])
            }
          end
        end

        def create
          dispatch_secured(headers: request_headers, required_permission: 'chartwebprem:write') do |principal|
            {
              status: 201,
              body: service.verify_reply(
                tenant_id: principal.tenant_id,
                actor_id: principal.actor_id,
                draft_reply: params[:draft_reply],
                claims: params.fetch(:claims, []),
                verified_source_ids: params.fetch(:verified_source_ids, []),
                idempotency_key: request_headers['Idempotency-Key']
              )
            }
          end
        end

        def update
          dispatch_secured(headers: request_headers, required_permission: 'chartwebprem:write') do |principal|
            {
              status: 200,
              body: service.update_reply(
                tenant_id: principal.tenant_id,
                actor_id: principal.actor_id,
                id: params[:id],
                expected_version: params[:expected_version],
                draft_reply: params[:draft_reply],
                claims: params[:claims],
                verified_source_ids: params[:verified_source_ids]
              )
            }
          end
        end

        def destroy
          dispatch_secured(headers: request_headers, required_permission: 'chartwebprem:write') do |principal|
            {
              status: 200,
              body: service.delete_reply(tenant_id: principal.tenant_id, id: params[:id])
            }
          end
        end

        private

        def request_headers
          request.headers
        end

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f44_service
        end
      end
    end
  end
end
