# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class OnboardingImporterController < BaseController
        def index
          dispatch_secured do |auth|
            {
              items: service.list_onboardings(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)),
              catalog: service.template_catalog(tenant_id: auth[:tenant_id])
            }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_onboarding(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_onboarding(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              workspace_name: params[:workspace_name],
              template_key: params.fetch(:template_key, 'saas_support'),
              stage: params.fetch(:stage, 'welcome'),
              rows: params[:rows] || [],
              custom_graph: params[:custom_graph],
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_onboarding(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              template_key: params[:template_key],
              rows: params[:rows],
              custom_graph: params[:custom_graph]
            )
          end
        end

        def advance
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.advance_stage(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              target_stage: params[:target_stage]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_onboarding(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f19_service
        end
      end
    end
  end
end
