# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class InferredCsatCesController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_inferences(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_inference(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_inference(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              conversation_id: params[:conversation_id],
              inferred_csat: params[:inferred_csat],
              effort_score_ces: params[:effort_score_ces],
              sarcasm_detected: params.fetch(:sarcasm_detected, false),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_inference(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              inferred_csat: params[:inferred_csat],
              effort_score_ces: params[:effort_score_ces],
              sarcasm_detected: params[:sarcasm_detected]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_inference(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f64_service
        end
      end
    end
  end
end
