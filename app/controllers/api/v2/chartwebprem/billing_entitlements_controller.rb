# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class BillingEntitlementsController < BaseController
        def index
          result = dispatch_secured(headers: request_headers, required_permission: 'read') do |principal|
            {
              status: 200,
              body: { items: service.list_entitlements(tenant_id: principal.tenant_id, limit: params.fetch(:limit, 50)) }
            }
          end
          render_dispatch(result)
        end

        def show
          result = dispatch_secured(headers: request_headers, required_permission: 'read') do |principal|
            {
              status: 200,
              body: service.get_entitlement(tenant_id: principal.tenant_id, id: params[:id])
            }
          end
          render_dispatch(result)
        end

        def create
          result = dispatch_secured(headers: request_headers, required_permission: 'write') do |principal|
            {
              status: 201,
              body: service.create_entitlement(
                tenant_id: principal.tenant_id,
                actor_id: principal.actor_id,
                plan_tier: params[:plan_tier],
                stripe_customer_id: params[:stripe_customer_id],
                overage_rate_cents: params.fetch(:overage_rate_cents, 1),
                billing_window: params.fetch(:billing_window, 'monthly'),
                idempotency_key: request_headers['Idempotency-Key'] || request_headers['idempotency-key']
              )
            }
          end
          render_dispatch(result)
        end

        def update
          result = dispatch_secured(headers: request_headers, required_permission: 'write') do |principal|
            {
              status: 200,
              body: service.update_entitlement(
                tenant_id: principal.tenant_id,
                actor_id: principal.actor_id,
                id: params[:id],
                expected_version: params[:expected_version],
                plan_tier: params[:plan_tier],
                stripe_customer_id: params[:stripe_customer_id],
                overage_rate_cents: params[:overage_rate_cents],
                billing_window: params[:billing_window]
              )
            }
          end
          render_dispatch(result)
        end

        def destroy
          result = dispatch_secured(headers: request_headers, required_permission: 'delete') do |principal|
            {
              status: 200,
              body: service.delete_entitlement(tenant_id: principal.tenant_id, id: params[:id])
            }
          end
          render_dispatch(result)
        end

        def meter
          result = dispatch_secured(headers: request_headers, required_permission: 'write') do |principal|
            {
              status: 200,
              body: service.meter_usage(
                tenant_id: principal.tenant_id,
                actor_id: principal.actor_id,
                id: params[:id],
                units: params[:units],
                operation: params.fetch(:operation, 'meter_usage')
              )
            }
          end
          render_dispatch(result)
        end

        private

        def request_headers
          respond_to?(:request) && request ? request.headers.to_h : {}
        end

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f20_service
        end
      end
    end
  end
end
