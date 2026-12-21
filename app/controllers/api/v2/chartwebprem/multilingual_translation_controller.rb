# frozen_string_literal: true

require_relative 'base_controller'
require_relative '../../../../../lib/chartwebprem/composition_root'

module Api
  module V2
    module Chartwebprem
      class MultilingualTranslationController < BaseController
        def index
          dispatch_secured do |auth|
            { items: service.list_translations(tenant_id: auth[:tenant_id], limit: params.fetch(:limit, 50)) }
          end
        end

        def show
          dispatch_secured do |auth|
            service.get_translation(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        def create
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.create_translation(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              conversation_id: params[:conversation_id],
              channel: params[:channel],
              source_lang: params[:source_lang],
              target_lang: params[:target_lang],
              original_text: params[:original_text],
              brand_glossary_terms: params.fetch(:brand_glossary_terms, []),
              show_original_toggle: params.fetch(:show_original_toggle, true),
              idempotency_key: request.headers['Idempotency-Key']
            )
          end
        end

        def update
          dispatch_secured(required_roles: %w[administrator agent]) do |auth|
            service.update_translation(
              tenant_id: auth[:tenant_id],
              actor_id: auth[:actor_id],
              id: params[:id],
              expected_version: params[:expected_version],
              target_lang: params[:target_lang],
              original_text: params[:original_text],
              brand_glossary_terms: params[:brand_glossary_terms],
              show_original_toggle: params[:show_original_toggle]
            )
          end
        end

        def destroy
          dispatch_secured(required_roles: %w[administrator]) do |auth|
            service.delete_translation(tenant_id: auth[:tenant_id], id: params[:id])
          end
        end

        private

        def service
          @service ||= ::Chartwebprem::CompositionRoot.f60_service
        end
      end
    end
  end
end
