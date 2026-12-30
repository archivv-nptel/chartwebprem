# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class WhatsappCostOptimizerController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_dispatches(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_dispatch(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_dispatch(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              phone_e164: params[:phone_e164],
              category: params[:category],
              template_body: params[:template_body],
              hours_since_customer_msg: params[:hours_since_customer_msg],
              customer_opted_in: params.fetch(:customer_opted_in, false),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_dispatch(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              category: params[:category],
              template_body: params[:template_body],
              hours_since_customer_msg: params[:hours_since_customer_msg],
              customer_opted_in: params[:customer_opted_in]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_dispatch(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f55_service
        end
      end
    end
  end
end
