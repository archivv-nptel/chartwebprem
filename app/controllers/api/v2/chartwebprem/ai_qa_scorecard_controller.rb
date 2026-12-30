# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class AiQaScorecardController < BaseController
        def index
          result = dispatch_secured(
            headers: request.headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            items = service.list_scorecards(
              tenant_id: principal.tenant_id,
              limit: params.fetch(:limit, 50)
            )
            { status: 200, body: { items: items } }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(
            headers: request.headers,
            required_permission: 'chartwebprem:read',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            record = service.get_scorecard(
              tenant_id: principal.tenant_id,
              id: params[:id]
            )
            { status: 200, body: record }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(
            headers: request.headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.create_scorecard(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              ticket_id: params[:ticket_id],
              agent_id: params[:agent_id],
              empathy_score: params[:empathy_score],
              accuracy_score: params[:accuracy_score],
              resolution_score: params[:resolution_score],
              compliance_score: params[:compliance_score],
              human_calibrated: params.fetch(:human_calibrated, false),
              idempotency_key: request.headers['Idempotency-Key']
            )
            { status: 201, body: envelope }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(
            headers: request.headers,
            required_permission: 'chartwebprem:write',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            envelope = service.update_scorecard(
              tenant_id: principal.tenant_id,
              actor_id: principal.actor_id,
              id: params[:id],
              expected_version: params[:expected_version],
              empathy_score: params[:empathy_score],
              accuracy_score: params[:accuracy_score],
              resolution_score: params[:resolution_score],
              compliance_score: params[:compliance_score],
              human_calibrated: params[:human_calibrated]
            )
            { status: 200, body: envelope }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(
            headers: request.headers,
            required_permission: 'chartwebprem:admin',
            requested_tenant_id: params[:tenant_id]
          ) do |principal|
            deleted = service.delete_scorecard(
              tenant_id: principal.tenant_id,
              id: params[:id]
            )
            { status: 200, body: deleted }
          end
          render_dispatch(result)
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f63_service
        end
      end
    end
  end
end
