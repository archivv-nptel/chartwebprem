# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class KnowledgeGapDrafterController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_drafts(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_draft(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_draft(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              gap_cluster_key: params[:gap_cluster_key],
              article_title: params[:article_title],
              draft_markdown: params[:draft_markdown],
              human_approved: params.fetch(:human_approved, false),
              resolved_ticket_count: params.fetch(:resolved_ticket_count, 1),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_draft(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              article_title: params[:article_title],
              draft_markdown: params[:draft_markdown],
              human_approved: params[:human_approved],
              resolved_ticket_count: params[:resolved_ticket_count]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_draft(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f67_service
        end
      end
    end
  end
end
