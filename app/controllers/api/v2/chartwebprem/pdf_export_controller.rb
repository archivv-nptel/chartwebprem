# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class PdfExportController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_export_jobs(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_export_job(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.create_export_job(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              title: params[:title],
              brand_hex: params[:brand_hex],
              sections: params[:sections],
              format: params[:format] || 'pdf_a4',
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.update_export_job(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              title: params[:title],
              brand_hex: params[:brand_hex],
              sections: params[:sections],
              format: params[:format],
              status: params[:status] || 'active'
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_export_job(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f24_service
        end
      end
    end
  end
end
