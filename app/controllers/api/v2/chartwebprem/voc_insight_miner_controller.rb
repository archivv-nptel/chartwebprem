# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class VocInsightMinerController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_insights(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_insight(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_insight(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              canonical_theme: params[:canonical_theme],
              category: params[:category],
              raw_quote: params[:raw_quote],
              linked_arr_usd: params[:linked_arr_usd],
              mention_count: params.fetch(:mention_count, 1),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_insight(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              canonical_theme: params[:canonical_theme],
              category: params[:category],
              raw_quote: params[:raw_quote],
              linked_arr_usd: params[:linked_arr_usd],
              mention_count: params[:mention_count]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_insight(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f65_service
        end
      end
    end
  end
end
