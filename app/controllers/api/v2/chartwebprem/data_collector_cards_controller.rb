# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class DataCollectorCardsController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_cards(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_card(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.create_card(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              required_fields: params[:required_fields],
              submitted_fields: params.fetch(:submitted_fields, {}),
              pii_fields: params.fetch(:pii_fields, []),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_card(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              submitted_fields: params[:submitted_fields],
              required_fields: params[:required_fields],
              pii_fields: params[:pii_fields]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_card(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f45_service
        end
      end
    end
  end
end
