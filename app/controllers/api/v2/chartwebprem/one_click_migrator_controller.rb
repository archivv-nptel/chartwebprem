# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class OneClickMigratorController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_jobs(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_job(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_job(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              source_platform: params[:source_platform],
              checkpoint_cursor: params.fetch(:checkpoint_cursor, 'cursor_0'),
              tickets_imported: params.fetch(:tickets_imported, 0),
              kb_articles_imported: params.fetch(:kb_articles_imported, 0),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_job(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              source_platform: params[:source_platform],
              checkpoint_cursor: params[:checkpoint_cursor],
              tickets_imported: params[:tickets_imported],
              kb_articles_imported: params[:kb_articles_imported]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_job(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f74_service
        end
      end
    end
  end
end
