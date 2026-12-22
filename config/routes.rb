Rails.application.routes.draw do
  # AUTH STARTS
  mount_devise_token_auth_for 'User', at: 'auth', controllers: {
    confirmations: 'devise_overrides/confirmations',
    passwords: 'devise_overrides/passwords',
    sessions: 'devise_overrides/sessions',
    token_validations: 'devise_overrides/token_validations',
    omniauth_callbacks: 'devise_overrides/omniauth_callbacks'
  }, via: [:get, :post]

  post 'resend_confirmation', to: 'auth/resend_confirmations#create'

  ## renders the frontend paths only if its not an api only server
  if ActiveModel::Type::Boolean.new.cast(ENV.fetch('CW_API_ONLY_SERVER', false))
    root to: 'api#index'
  else
    root to: 'dashboard#index'

    get '/app', to: 'dashboard#index'
    # Shareable install link for the Captain tools catalog; the dashboard picks the account and assistant
    get '/captain/toolsets/install', to: redirect(status: 302) { |_params, request|
      "/app/captain/toolsets/install?#{request.params.slice(:source).to_query}"
    }
    get '/app/*params', to: 'dashboard#index'
    get '/app/accounts/:account_id/settings/inboxes/new/twitter', to: 'dashboard#index', as: 'app_new_twitter_inbox'
    get '/app/accounts/:account_id/settings/inboxes/new/microsoft', to: 'dashboard#index', as: 'app_new_microsoft_inbox'
    get '/app/accounts/:account_id/settings/inboxes/new/instagram', to: 'dashboard#index', as: 'app_new_instagram_inbox'
    get '/app/accounts/:account_id/settings/inboxes/new/tiktok', to: 'dashboard#index', as: 'app_new_tiktok_inbox'
    get '/app/accounts/:account_id/settings/inboxes/new/:inbox_id/agents', to: 'dashboard#index', as: 'app_twitter_inbox_agents'
    get '/app/accounts/:account_id/settings/inboxes/new/:inbox_id/agents', to: 'dashboard#index', as: 'app_email_inbox_agents'
    get '/app/accounts/:account_id/settings/inboxes/new/:inbox_id/agents', to: 'dashboard#index', as: 'app_instagram_inbox_agents'
    get '/app/accounts/:account_id/settings/inboxes/new/:inbox_id/agents', to: 'dashboard#index', as: 'app_tiktok_inbox_agents'
    get '/app/accounts/:account_id/settings/inboxes/:inbox_id', to: 'dashboard#index', as: 'app_instagram_inbox_settings'
    get '/app/accounts/:account_id/settings/inboxes/:inbox_id', to: 'dashboard#index', as: 'app_tiktok_inbox_settings'
    get '/app/accounts/:account_id/settings/inboxes/:inbox_id', to: 'dashboard#index', as: 'app_email_inbox_settings'
    get '/app/accounts/:account_id/onboarding/inbox-setup', to: 'dashboard#index', as: 'app_onboarding_inbox_setup'

    resource :widget, only: [:show]
    namespace :survey do
      resources :responses, only: [:show]
    end
    resource :slack_uploads, only: [:show]
  end

  get '/health', to: 'health#show'
  get '/robots.txt', to: 'robots#show', format: false
  get '/api', to: 'api#index'
  namespace :api, defaults: { format: 'json' } do
    namespace :v1 do
      # ----------------------------------
      # start of account scoped api routes
      resources :accounts, only: [:create, :show, :update] do
        member do
          post :update_active_at
          get :cache_keys
        end

        scope module: :accounts do
          if ChatwootApp.enterprise?
            resources :monitors, only: [:index, :show, :create, :update, :destroy] do
              collection do
                post :preview
                get 'preview/:token', action: :preview_status
              end
              member do
                get :timeseries
                get :conversations
                post :retry_evaluations
                post :resume
              end
            end
          end
          namespace :actions do
            resource :contact_merge, only: [:create]
          end
          resource :bulk_actions, only: [:create]
          resource :onboarding, only: [:update] do
            get :help_center_generation
          end
          resources :agents, only: [:index, :create, :update, :destroy] do
            post :bulk_create, on: :collection
          end
          namespace :captain do
            resource :preferences, only: [:show, :update]
            resources :assistants do
              member do
                delete :avatar
                post :playground
                get :metrics
                get :faq_stats
                get :summary
                get :drilldown
              end
              resource :stats, only: [], controller: :assistant_stats do
                get :drilldown
                get :overview
                get :overview_summary
                get :resolution_flow
                get :resolution_trend
              end
              collection do
                get :tools
              end
              resources :inboxes, only: [:index, :create, :destroy], param: :inbox_id
              resources :scenarios
            end
            resources :agent_sessions, only: [:show]
            resources :assistant_responses do
              get :drilldown, on: :member
            end
            resources :faq_suggestions, only: [:index, :show, :update] do
              post :approve, on: :member
              post :dismiss, on: :member
            end
            resources :message_reports, only: [:create]
            resources :bulk_actions, only: [:create]
            resources :copilot_threads, only: [:index, :create] do
              post :stop, on: :member
              resources :copilot_messages, only: [:index, :create]
            end
            resources :copilot_runs, only: [] do
              post :approve, on: :member
              post :reject, on: :member
            end
            resources :custom_tools do
              post :test, on: :collection
            end
            resources :mcp_servers, only: [:index, :show, :create, :update, :destroy] do
              post :discover, on: :collection
              member do
                get :live_tools
                get :authorization_url
                post :approve_tool
              end
            end
            resource :tools_manifest, only: [] do
              get :installed
              post :preview
              post :install
              delete :uninstall
            end
            resources :documents, only: [:index, :show, :create, :destroy] do
              post :sync, on: :member
              get :drilldown, on: :member
            end
            resource :tasks, only: [], controller: 'tasks' do
              post :rewrite
              post :summarize
              post :reply_suggestion
              post :follow_up
            end
          end
          resource :saml_settings, only: [:show, :create, :update, :destroy] do
            post :refresh
          end
          resources :agent_bots, only: [:index, :create, :show, :update, :destroy] do
            delete :avatar, on: :member
            post :reset_access_token, on: :member
            post :reset_secret, on: :member
          end
          resources :contact_inboxes, only: [] do
            collection do
              post :filter
            end
          end
          resources :assignable_agents, only: [:index]
          resource :audit_logs, only: [:show]
          resources :callbacks, only: [] do
            collection do
              post :register_facebook_page
              get :register_facebook_page
              post :facebook_pages
              post :reauthorize_page
            end
          end
          resources :canned_responses, only: [:index, :create, :update, :destroy]
          resources :automation_rules, only: [:index, :create, :show, :update, :destroy] do
            post :clone
          end
          resources :macros, only: [:index, :create, :show, :update, :destroy] do
            post :execute, on: :member
          end
          resources :sla_policies, only: [:index, :create, :show, :update, :destroy]
          resources :custom_roles, only: [:index, :create, :show, :update, :destroy]
          resources :agent_capacity_policies, only: [:index, :create, :show, :update, :destroy] do
            scope module: :agent_capacity_policies do
              resources :users, only: [:index, :create, :destroy]
              resources :inbox_limits, only: [:create, :update, :destroy]
            end
          end
          resources :campaigns, only: [:index, :create, :show, :update, :destroy] do
            if ChatwootApp.enterprise?
              get 'analytics/metrics', to: 'campaigns/analytics#metrics'
              get 'analytics/contacts', to: 'campaigns/analytics#contacts'
            end
          end
          resources :dashboard_apps, only: [:index, :show, :create, :update, :destroy]
          namespace :channels do
            resource :twilio_channel, only: [:create]
          end
          resources :conversations, only: [:index, :create, :show, :update, :destroy] do
            collection do
              get :meta
              get :search
              get :unread_counts, to: 'conversations/unread_counts#index'
              post :filter
            end
            scope module: :conversations do
              resources :campaign_history, only: [:index] if ChatwootApp.enterprise?
              resources :messages, only: [:index, :create, :destroy, :update] do
                post :auto_translate, on: :collection if ChatwootApp.enterprise?
                member do
                  post :translate
                  post :retry
                end
              end
              resource :contact_info_request, only: [:show, :create]
              resources :assignments, only: [:create]
              resources :labels, only: [:create, :index]
              resource :participants, only: [:show, :create, :update, :destroy]
              resource :direct_uploads, only: [:create]
              resource :draft_messages, only: [:show, :update, :destroy]
              resource :suggestions, only: [] do
                get :labels
                get :priority
              end
            end
            member do
              post :mute
              post :unmute
              post :transcript
              post :toggle_status
              post :toggle_priority
              post :toggle_typing_status
              post :update_last_seen
              post :unread
              post :custom_attributes
              post :destroy_custom_attributes
              get :attachments
              get :inbox_assistant
              get :reporting_events if ChatwootApp.enterprise?
            end
          end

          resources :search, only: [:index] do
            collection do
              get :conversations
              get :messages
              get :contacts
              get :articles
            end
          end

          resources :companies, only: [:index, :show, :create, :update, :destroy] do
            collection do
              get :search
            end
            member do
              post :destroy_custom_attributes
              delete :avatar
            end
            scope module: :companies do
              resources :contacts, only: [:index, :create, :destroy] do
                collection do
                  get :search
                end
              end
              resources :conversations, only: [:index] do
                collection do
                  post :filter
                end
              end
              resources :notes, only: [:index]
              resource :enrichment, only: [:create] if ChatwootApp.enterprise?
            end
          end
          resources :contacts, only: [:index, :show, :update, :create, :destroy] do
            collection do
              get :active
              get :search
              post :filter
              post :import
              post :export
            end
            member do
              get :contactable_inboxes
              post :destroy_custom_attributes
              delete :avatar
            end
            scope module: :contacts do
              resources :conversations, only: [:index]
              resources :contact_inboxes, only: [:create]
              resources :labels, only: [:create, :index]
              resources :notes
              get :attachments, to: 'attachments#index'
              post :call, on: :member, to: 'calls#create' if ChatwootApp.enterprise?
            end
          end
          resources :data_exports, only: [:index, :show, :create] do
            member do
              get :download
              post :rerun
            end
          end
          resources :data_imports, only: [:index, :show, :create] do
            collection do
              post :validate_source
            end
            member do
              post :start
              post :retry, action: :retry_import
              post :abandon
              get :error_logs
              get :skip_logs
              get :rejected_rows
            end
          end
          resources :csat_survey_responses, only: [:index] do
            collection do
              get :metrics
              get :download
            end
            member do
              patch :update if ChatwootApp.enterprise?
            end
          end
          resources :applied_slas, only: [:index] do
            collection do
              get :metrics
              get :download
            end
          end
          resources :reporting_events, only: [:index] if ChatwootApp.enterprise?

          if ChatwootApp.enterprise?
            resources :calls, only: [:index]
            resources :whatsapp_calls, only: [:show] do
              member do
                post :accept
                post :reject
                post :dismiss
                post :terminate
                post :upload_recording
              end
              collection do
                post :initiate
              end
            end
          end

          resources :custom_attribute_definitions, only: [:index, :show, :create, :update, :destroy]
          resources :custom_filters, only: [:index, :show, :create, :update, :destroy]
          resource :branded_email_layout, only: [:show, :update]
          resources :inboxes, only: [:index, :show, :create, :update, :destroy] do
            get :assignable_agents, on: :member
            get :campaigns, on: :member
            get :agent_bot, on: :member
            get :message_templates, on: :member
            post :set_agent_bot, on: :member
            delete :avatar, on: :member
            post :sync_templates, on: :member
            put :whatsapp_business_management_token, on: :member
            get :health, on: :member
            post :register_webhook, on: :member
            post :reset_secret, on: :member
            post :rotate_hmac_token, on: :member
            if ChatwootApp.enterprise?
              resource :conference, only: %i[create destroy], controller: 'conference' do
                get :token, on: :member
                post :dismiss, on: :member
                patch :hold, on: :member
              end
              post :enable_whatsapp_calling, on: :member
              post :disable_whatsapp_calling, on: :member
              post :set_inbound_calls, on: :member
              post :set_call_recording, on: :member
              post :set_whatsapp_callback_permission, on: :member
              resources :call_announcements, only: [:update], param: :kind, controller: 'inboxes/call_announcements'
              resource :call_routing, only: [:update], controller: 'inboxes/call_routings'
              resource :whatsapp_call_hours, only: [:show, :update], controller: 'inboxes/whatsapp_call_hours'
            end

            resource :csat_template, only: [:show, :create], controller: 'inbox_csat_templates' do
              post :analyze, on: :collection
            end
          end

          resources :inbox_members, only: [:create, :show], param: :inbox_id do
            collection do
              delete :destroy
              patch :update
            end
          end
          resources :labels, only: [:index, :show, :create, :update, :destroy]

          resources :notifications, only: [:index, :update, :destroy] do
            collection do
              post :read_all
              get :unread_count
              post :destroy_all
            end
            member do
              post :snooze
              post :unread
            end
          end
          resource :notification_settings, only: [:show, :update]

          resources :teams do
            resources :team_members, only: [:index, :create] do
              collection do
                delete :destroy
                patch :update
              end
            end
          end

          # Assignment V2 Routes
          resources :assignment_policies do
            resources :inboxes, only: [:index, :create, :destroy], module: :assignment_policies
          end

          resources :inboxes, only: [] do
            resource :assignment_policy, only: [:show, :create, :destroy], module: :inboxes
          end

          namespace :twitter do
            resource :authorization, only: [:create]
          end

          namespace :microsoft do
            resource :authorization, only: [:create]
          end

          namespace :google do
            resource :authorization, only: [:create]
          end

          namespace :instagram do
            resource :authorization, only: [:create]
            post 'accounts', to: 'connections#accounts'
            resources :connections, only: [:create]
          end

          namespace :tiktok do
            resource :authorization, only: [:create]
          end

          namespace :notion do
            resource :authorization, only: [:create]
          end

          namespace :whatsapp do
            resource :authorization, only: [:create]
            resource :access_request, only: [:create] if ChatwootApp.enterprise?
            post 'manual/preview', to: 'manual_setup#preview'
            post 'manual/connect', to: 'manual_setup#connect'
            get 'manual/:inbox_id/webhook_status', to: 'manual_setup#webhook_status'
            post 'manual/:inbox_id/setup_webhook', to: 'manual_setup#setup_webhook'
          end

          resources :webhooks, only: [:index, :create, :update, :destroy]
          namespace :integrations do
            resource :stripe, controller: 'stripe', only: [:show, :destroy] do
              post :auth
              get :customer
            end
            resources :apps, only: [:index, :show]
            resources :hooks, only: [:show, :create, :update, :destroy] do
              member do
                post :process_event
              end
            end
            resource :slack, only: [:create, :update, :destroy], controller: 'slack' do
              member do
                get :list_all_channels
              end
            end
            resource :dyte, controller: 'dyte', only: [] do
              collection do
                post :create_a_meeting
                post :add_participant_to_meeting
              end
            end
            resource :shopify_custom_app, controller: 'shopify_custom_apps', only: [:show, :create, :update, :destroy]
            resource :shopify, controller: 'shopify', only: [:destroy] do
              collection do
                post :auth
                post :complete_install
                get :orders
              end
            end
            resource :linear, controller: 'linear', only: [] do
              collection do
                delete :destroy
                get :teams
                get :team_entities
                post :create_issue
                post :link_issue
                post :unlink_issue
                get :search_issue
                get :linked_issues
              end
            end
            resource :notion, controller: 'notion', only: [] do
              collection do
                delete :destroy
              end
            end
          end
          resources :portals do
            member do
              patch :archive
              delete :logo
              delete :remove_locale
              post :send_instructions
              get :ssl_status
            end
            resources :categories do
              post :reorder, on: :collection
            end
            namespace :articles do
              resource :bulk_actions, only: [] do
                post :translate
                patch :update_status
                patch :update_category
                delete :delete_articles
              end
            end
            resources :articles do
              post :reorder, on: :collection
              get :preview_token, on: :member
            end
          end

          resources :upload, only: [:create]
        end
      end
      # end of account scoped api routes
      # ----------------------------------

      namespace :integrations do
        resources :webhooks, only: [:create]
      end

      # Frontend API endpoint to trigger SAML authentication flow
      post 'auth/saml_login', to: 'auth#saml_login'

      resource :profile, only: [:show, :update] do
        delete :avatar, on: :collection
        member do
          post :availability
          post :auto_offline
          post :work_preferences
          put :set_active_account
          post :resend_confirmation
          post :reset_access_token
        end

        # MFA routes
        scope module: 'profile' do
          resource :mfa, controller: 'mfa', only: [:show, :create, :destroy] do
            post :verify
            post :backup_codes
          end
          resources :sessions, only: [:index, :destroy]
          resource :trusted_devices, only: [:destroy]
        end
      end

      resource :notification_subscriptions, only: [:create, :destroy]

      namespace :widget do
        resource :direct_uploads, only: [:create]
        resource :config, only: [:create]
        resources :campaigns, only: [:index]
        resources :events, only: [:create]
        resources :messages, only: [:index, :create, :update]
        resources :conversations, only: [:index, :create] do
          collection do
            post :destroy_custom_attributes
            post :set_custom_attributes
            post :update_last_seen
            post :toggle_typing
            post :transcript
            get  :toggle_status
          end
        end
        resource :contact, only: [:show, :update] do
          collection do
            post :destroy_custom_attributes
            patch :set_user
          end
        end
        resources :inbox_members, only: [:index]
        resources :labels, only: [:create, :destroy]
        namespace :integrations do
          resource :dyte, controller: 'dyte', only: [] do
            collection do
              post :add_participant_to_meeting
            end
          end
        end
      end
    end

    namespace :v2 do
      resources :accounts, only: [:create] do
        scope module: :accounts do
          resources :summary_reports, only: [] do
            collection do
              get :agent
              get :team
              get :inbox
              get :label
              get :channel
            end
          end
          resources :reports, only: [:index] do
            collection do
              get :summary
              get :bot_summary
              get :agents
              get :inboxes
              get :labels
              get :teams
              get :conversations
              get :conversations_summary
              get :conversation_traffic
              get :drilldown
              get :bot_metrics
              get :inbox_label_matrix
              get :first_response_time_distribution
              get :outgoing_messages_count
            end
          end
          resource :year_in_review, only: [:show]
          resources :live_reports, only: [] do
            collection do
              get :conversation_metrics
              get :grouped_conversation_metrics
            end
          end
        end
      end
      namespace :chartwebprem do
        resources :copilot, controller: :copilot_sidecar, only: %i[index show create update destroy] do
          member { get :stream }
        end
        resources :'ts-ai-agent-co-pilot-sidecar', controller: :copilot_sidecar, only: %i[index show create update destroy] do
          member { get :stream }
        end

        resources :omnichannel, controller: :omnichannel_inbox, only: %i[index show create update destroy] do
          member { get :stream }
        end
        resources :'omnichannel-unified-inbox-web-wa-email', controller: :omnichannel_inbox, only: %i[index show create update destroy] do
          member { get :stream }
        end

        resources :'kb-deflection', controller: :kb_deflection, only: %i[index show create update destroy] do
          collection { post :deflect }
          member { post :compact }
        end
        resources :'r42-knowledge-base-autonomous-deflection', controller: :kb_deflection, only: %i[index show create update destroy] do
          collection { post :deflect }
          member { post :compact }
        end

        resources :'sla-routing', controller: :sla_routing, only: %i[index show create update destroy] do
          member { post :evaluate }
        end
        resources :'sla-timers-escalation-routing', controller: :sla_routing, only: %i[index show create update destroy] do
          member { post :evaluate }
        end

        resources :'crm-sidebar', controller: :crm_sidebar, only: %i[index show create update destroy] do
          member do
            post :evaluate
            get :audit_chain
          end
        end
        resources :'r26-crm-account-context-sidebar', controller: :crm_sidebar, only: %i[index show create update destroy] do
          member do
            post :evaluate
            get :audit_chain
          end
        end
        resources :'voice-escalation', controller: :voice_escalation, only: %i[index show create update destroy] do
          member { get :stream }
        end
        resources :'r27-live-voice-screen-share-escalation', controller: :voice_escalation, only: %i[index show create update destroy] do
          member { get :stream }
        end

        resources :'csat-nps', controller: :csat_nps_handoff, only: %i[index show create update destroy] do
          member do
            post :dispatch_survey
            get :stream
          end
        end
        resources :'csat-nps-handoff-to-r22-surveys', controller: :csat_nps_handoff, only: %i[index show create update destroy] do
          member do
            post :dispatch_survey
            get :stream
          end
        end

        resources :'multi-brand', controller: :multi_brand_portal, only: %i[index show create update destroy] do
          member do
            post :execute_hook
            get :stream
          end
        end
        resources :'multi-brand-help-center-portal', controller: :multi_brand_portal, only: %i[index show create update destroy] do
          member do
            post :execute_hook
            get :stream
          end
        end

        resources :'rebac-isolation', controller: :rebac_tenant_isolation, only: %i[index show create update destroy] do
          collection do
            post :check
            post :replay_outbox
          end
        end
        resources :'r22-authzed-rebac-tenant-isolation', controller: :rebac_tenant_isolation, only: %i[index show create update destroy] do
          collection do
            post :check
            post :replay_outbox
          end
        end

        resources :'ai-router', controller: :ai_router_dlp, only: %i[index show create update destroy] do
          member { post :route_request }
        end
        resources :'r38-unified-ai-router-dlp-guardrails', controller: :ai_router_dlp, only: %i[index show create update destroy] do
          member { post :route_request }
        end
        resources :'telemetry-slo', controller: :telemetry_slo, only: %i[index show create update destroy]
        resources :'r07-telemetry-error-usage-metering-hook', controller: :telemetry_slo, only: %i[index show create update destroy]

        resources :'mcp-gateway', controller: :mcp_gateway, only: %i[index show create update destroy] do
          member do
            post :approve
            post :reject
          end
        end
        resources :'typed-mcp-server-tool-schema-contract', controller: :mcp_gateway, only: %i[index show create update destroy] do
          member do
            post :approve
            post :reject
          end
        end

        resources :'cloudevents-bridge', controller: :cloudevents_bridge, only: %i[index show create update destroy] do
          collection { get :poll }
          member do
            post :ack
            get :stream
          end
        end
        resources :'r03-cloudevents-durable-workflow-bridge', controller: :cloudevents_bridge, only: %i[index show create update destroy] do
          collection { get :poll }
          member do
            post :ack
            get :stream
          end
        end

        resources :'hybrid-search', controller: :hybrid_search, only: %i[index show create update destroy] do
          member { post :query }
        end
        resources :'r24-hybrid-lexical-vector-search-adapter', controller: :hybrid_search, only: %i[index show create update destroy] do
          member { post :query }
        end

        resources :'ci-quality-suite', controller: :ci_quality_suite, only: %i[index show create update destroy] do
          member { post :evaluate_gate }
        end
        resources :'automated-contract-load-regression-ci-suite', controller: :ci_quality_suite, only: %i[index show create update destroy] do
          member { post :evaluate_gate }
        end
        resources :'sdk-grants', controller: :sdk_grants, only: %i[index show create update destroy]
        resources :'frozen-v1-0-openapi-grpc-typed-client-sdks', controller: :sdk_grants, only: %i[index show create update destroy]

        resources :'storage-partitions', controller: :storage_partitions, only: %i[index show create update destroy] do
          member { post :backup_manifest }
        end
        resources :'postgres-object-store-partitioning-backup', controller: :storage_partitions, only: %i[index show create update destroy] do
          member { post :backup_manifest }
        end

        resources :'e2ee-vault', controller: :e2ee_vault, only: %i[index show create update destroy] do
          member { post :decrypt }
        end
        resources :'r08-zero-knowledge-e2ee-sensitive-vault-mode', controller: :e2ee_vault, only: %i[index show create update destroy] do
          member { post :decrypt }
        end

        resources :'onboarding-importer', controller: :onboarding_importer, only: %i[index show create update destroy] do
          member { post :advance }
        end
        resources :'zero-friction-importer-interactive-templates', controller: :onboarding_importer, only: %i[index show create update destroy] do
          member { post :advance }
        end

        resources :'billing-entitlements', controller: :billing_entitlements, only: %i[index show create update destroy] do
          member { post :meter }
        end
        resources :'stripe-usage-metering-self-serve-billing', controller: :billing_entitlements, only: %i[index show create update destroy] do
          member { post :meter }
        end
        resources :'edge-perf', controller: :edge_perf, only: %i[index show create update destroy]
        resources :'edge-caching-streaming-latency-optimization', controller: :edge_perf, only: %i[index show create update destroy]

        resources :'crdt-collab', controller: :crdt_collab, only: %i[index show create update destroy] do
          member { post :apply_delta }
        end
        resources :'r11-crdt-multiplayer-co-editing-presence', controller: :crdt_collab, only: %i[index show create update destroy] do
          member { post :apply_delta }
        end

        resources :'embedded-analytics', controller: :embedded_analytics, only: %i[index show create update destroy] do
          member { post :mint_token }
        end
        resources :'r37-embedded-analytics-executive-dashboards', controller: :embedded_analytics, only: %i[index show create update destroy] do
          member { post :mint_token }
        end

        resources :'pdf-export', controller: :pdf_export, only: %i[index show create update destroy]
        resources :'r01-deterministic-pdf-branded-report-export', controller: :pdf_export, only: %i[index show create update destroy]

        resources :'feature-flags', controller: :feature_flags, only: %i[index show create update destroy] do
          member { post :evaluate }
        end
        resources :'r16-feature-flags-controlled-rollout-sdk', controller: :feature_flags, only: %i[index show create update destroy] do
          member { post :evaluate }
        end
        resources :'email-edge', controller: :email_edge, only: %i[index show create update destroy] do
          collection { post :verify_reply }
        end
        resources :'r25-branded-email-edge-inbound-reply-pipe', controller: :email_edge, only: %i[index show create update destroy] do
          collection { post :verify_reply }
        end

        resources :'sso-scim', controller: :sso_scim, only: %i[index show create update destroy]
        resources :'sso-saml-oidc-scim-immutable-audit-log', controller: :sso_scim, only: %i[index show create update destroy]

        resources :'lightrag-graph', controller: :lightrag_graph, only: %i[index show create update destroy] do
          member { post :query_hops }
        end
        resources :'r42-lightrag-multi-hop-context-enrichment', controller: :lightrag_graph, only: %i[index show create update destroy] do
          member { post :query_hops }
        end

        resources :'voice-tts', controller: :voice_tts, only: %i[index show create update destroy]
        resources :'r02-multilingual-tts-r10-voice-command-mode', controller: :voice_tts, only: %i[index show create update destroy]

        resources :'neural-ocr', controller: :neural_ocr, only: %i[index show create update destroy]
        resources :'r34-neural-ocr-r43-attachment-ingestion', controller: :neural_ocr, only: %i[index show create update destroy]
        resources :'sovereign-bundle', controller: :sovereign_bundle, only: %i[index show create update destroy]
        resources :'air-gapped-sovereign-docker-helm-bundle', controller: :sovereign_bundle, only: %i[index show create update destroy]

        resources :'plugin-runtime', controller: :plugin_runtime, only: %i[index show create update destroy] do
          member { post :invoke_hook }
        end
        resources :'sandboxed-plugin-marketplace-hook-runtime', controller: :plugin_runtime, only: %i[index show create update destroy] do
          member { post :invoke_hook }
        end

        resources :'i18n-compliance', controller: :i18n_compliance, only: %i[index show create update destroy]
        resources :'full-i18n-rtl-regional-compliance-pack', controller: :i18n_compliance, only: %i[index show create update destroy]

        resources :'offline-pwa', controller: :offline_pwa, only: %i[index show create update destroy]
        resources :'offline-first-responsive-pwa-push-alerts', controller: :offline_pwa, only: %i[index show create update destroy]

        resources :'autonomous-agent', controller: :autonomous_agent, only: %i[index show create update destroy]
        resources :'self-optimizing-autonomous-domain-agent-v2', controller: :autonomous_agent, only: %i[index show create update destroy]
        resources :'multi-region', controller: :multi_region, only: %i[index show create update destroy]
        resources :'active-active-multi-region-geo-replication', controller: :multi_region, only: %i[index show create update destroy]

        resources :'federation-marketplace', controller: :federation_marketplace, only: %i[index show create update destroy] do
          collection { post :verify_handshake }
        end
        resources :'cross-org-federated-sharing-data-marketplace', controller: :federation_marketplace, only: %i[index show create update destroy] do
          collection { post :verify_handshake }
        end

        resources :'standalone-web', controller: :standalone_web, only: %i[index show create update destroy]
        resources :'standalone-web-application', controller: :standalone_web, only: %i[index show create update destroy]

        resources :'desktop-app', controller: :desktop_app, only: %i[index show create update destroy] do
          member { post :reconcile_delta }
        end
        resources :'native-desktop-application', controller: :desktop_app, only: %i[index show create update destroy] do
          member { post :reconcile_delta }
        end

        resources :'platform-integration', controller: :platform_integration, only: %i[index show create update destroy]
        resources :'p1-meridian-revenue-os-platform-integration', controller: :platform_integration, only: %i[index show create update destroy]
        resources :'mcp-action-engine', controller: :mcp_action_engine, only: %i[index show create update destroy]
        resources :'deterministic-mcp-action-procedure-engine', controller: :mcp_action_engine, only: %i[index show create update destroy]

        resources :'replay-simulator', controller: :replay_simulator, only: %i[index show create update destroy]
        resources :'pre-deployment-ai-resolution-replay-simulator', controller: :replay_simulator, only: %i[index show create update destroy]

        resources :'frustration-gate', controller: :frustration_gate, only: %i[index show create update destroy]
        resources :'real-time-frustration-churn-risk-escalation-gate', controller: :frustration_gate, only: %i[index show create update destroy]

        resources :'citation-guard', controller: :citation_guard, only: %i[index show create update destroy]
        resources :'zero-hallucination-citation-locked-reply-guard', controller: :citation_guard, only: %i[index show create update destroy]

        resources :'data-collector-cards', controller: :data_collector_cards, only: %i[index show create update destroy]
        resources :'multi-turn-structured-data-collector-cards', controller: :data_collector_cards, only: %i[index show create update destroy]
        resources :'reopen-guard', controller: :reopen_guard, only: %i[index show create update destroy]
        resources :'autonomous-post-resolution-follow-up-reopen-guard', controller: :reopen_guard, only: %i[index show create update destroy]

        resources :'shared-channel-hub', controller: :shared_channel_hub, only: %i[index show create update destroy]
        resources :'native-b2b-slack-connect-ms-teams-shared-channel-hub', controller: :shared_channel_hub, only: %i[index show create update destroy]

        resources :'side-conversation-escalation', controller: :side_conversation_escalation, only: %i[index show create update destroy]
        resources :'side-conversation-engineering-escalation', controller: :side_conversation_escalation, only: %i[index show create update destroy]

        resources :'collision-lock', controller: :collision_lock, only: %i[index show create update destroy]
        resources :'multiplayer-agent-collision-lock-live-co-drafting', controller: :collision_lock, only: %i[index show create update destroy]

        resources :'customer-portal', controller: :customer_portal, only: %i[index show create update destroy]
        resources :'unified-customer-portal-org-wide-ticket-sharing', controller: :customer_portal, only: %i[index show create update destroy]
        resources :'revenue-sla-engine', controller: :revenue_sla_engine, only: %i[index show create update destroy]
        resources :'r26-revenue-tier-renewal-aware-sla-engine', controller: :revenue_sla_engine, only: %i[index show create update destroy]

        resources :'business-hours-sla-clock', controller: :business_hours_sla_clock, only: %i[index show create update destroy]
        resources :'follow-the-sun-holiday-shift-business-hours-sla-clock', controller: :business_hours_sla_clock,
                                                                            only: %i[index show create update destroy]

        resources :'skills-routing-engine', controller: :skills_routing_engine, only: %i[index show create update destroy]
        resources :'skills-language-capacity-weighted-routing-engine', controller: :skills_routing_engine, only: %i[index show create update destroy]

        resources :'predictive-sla-swarm', controller: :predictive_sla_swarm, only: %i[index show create update destroy]
        resources :'predictive-sla-breach-auto-swarm-escalation', controller: :predictive_sla_swarm, only: %i[index show create update destroy]

        resources :'whatsapp-cost-optimizer', controller: :whatsapp_cost_optimizer, only: %i[index show create update destroy]
        resources :'zero-markup-meta-whatsapp-business-cost-optimizer', controller: :whatsapp_cost_optimizer,
                                                                        only: %i[index show create update destroy]
        resources :'social-dm-bridge', controller: :social_dm_bridge, only: %i[index show create update destroy]
        resources :'r12-postiz-bidirectional-social-dm-escalation-bridge', controller: :social_dm_bridge, only: %i[index show create update destroy]

        resources :'email-edge-bridge', controller: :email_edge_bridge, only: %i[index show create update destroy]
        resources :'transactional-email-edge-bridge-r25-thread-de-duper', controller: :email_edge_bridge, only: %i[index show create update destroy]

        resources :'outage-banner-deflection', controller: :outage_banner_deflection, only: %i[index show create update destroy]
        resources :'in-app-proactive-outage-banners-incident-deflection', controller: :outage_banner_deflection,
                                                                          only: %i[index show create update destroy]

        resources :'voice-warm-handoff', controller: :voice_warm_handoff, only: %i[index show create update destroy]
        resources :'r27-livekit-webrtc-sip-voice-agent-to-human-warm-handoff', controller: :voice_warm_handoff,
                                                                               only: %i[index show create update destroy]

        resources :'multilingual-translation', controller: :multilingual_translation, only: %i[index show create update destroy]
        resources :'live-real-time-multilingual-voice-chat-translation', controller: :multilingual_translation,
                                                                         only: %i[index show create update destroy]
        resources :'cobrowse-session-replay', controller: :cobrowse_session_replay, only: %i[index show create update destroy]
        resources :'live-co-browsing-permissioned-session-replay-peek', controller: :cobrowse_session_replay,
                                                                        only: %i[index show create update destroy]

        resources :'callback-booking-card', controller: :callback_booking_card, only: %i[index show create update destroy]
        resources :'one-click-r18-callback-screen-share-booking-card', controller: :callback_booking_card, only: %i[index show create update destroy]

        resources :'ai-qa-scorecard', controller: :ai_qa_scorecard, only: %i[index show create update destroy]
        resources :'100-automated-ai-qa-scorecard-coaching-rubric', controller: :ai_qa_scorecard, only: %i[index show create update destroy]

        resources :'inferred-csat-ces', controller: :inferred_csat_ces, only: %i[index show create update destroy]
        resources :'survey-less-inferred-csat-effort-score-ces-engine', controller: :inferred_csat_ces, only: %i[index show create update destroy]

        resources :'voc-insight-miner', controller: :voc_insight_miner, only: %i[index show create update destroy]
        resources :'voice-of-customer-voc-bug-feature-request-miner', controller: :voc_insight_miner, only: %i[index show create update destroy]
        resources :'prompt-ab-experimentation', controller: :prompt_ab_experimentation, only: %i[index show create update destroy]
        resources :'r16-support-script-ai-prompt-ab-experimentation', controller: :prompt_ab_experimentation,
                                                                      only: %i[index show create update destroy]

        resources :'knowledge-gap-drafter', controller: :knowledge_gap_drafter, only: %i[index show create update destroy]
        resources :'self-healing-help-center-knowledge-gap-auto-drafter', controller: :knowledge_gap_drafter,
                                                                          only: %i[index show create update destroy]

        resources :'geo-help-center', controller: :geo_help_center, only: %i[index show create update destroy]
        resources :'geo-ready-help-center-llms-txt-md-r24-hybrid-search', controller: :geo_help_center, only: %i[index show create update destroy]

        resources :'multibrand-help-centers', controller: :multibrand_help_centers, only: %i[index show create update destroy]
        resources :'multi-brand-multi-language-help-centers-custom-domains', controller: :multibrand_help_centers,
                                                                             only: %i[index show create update destroy]

        resources :'troubleshooter-trees', controller: :troubleshooter_trees, only: %i[index show create update destroy]
        resources :'interactive-product-troubleshooter-decision-trees', controller: :troubleshooter_trees, only: %i[index show create update destroy]
        resources :'pii-pci-redaction-vault', controller: :pii_pci_redaction_vault, only: %i[index show create update destroy]
        resources :'real-time-pii-pci-auto-redaction-hipaa-vault-mode', controller: :pii_pci_redaction_vault,
                                                                        only: %i[index show create update destroy]

        resources :'rebac-custom-roles', controller: :rebac_custom_roles, only: %i[index show create update destroy]
        resources :'granular-r22-rebac-custom-roles-scopes-audit-logs', controller: :rebac_custom_roles, only: %i[index show create update destroy]

        resources :'support-mcp-server', controller: :support_mcp_server, only: %i[index show create update destroy]
        resources :'production-support-mcp-server-for-external-ai-agents', controller: :support_mcp_server, only: %i[index show create update destroy]

        resources :'one-click-migrator', controller: :one_click_migrator, only: %i[index show create update destroy]
        resources :'zero-downtime-intercom-zendesk-freshdesk-one-click-migrator', controller: :one_click_migrator,
                                                                                  only: %i[index show create update destroy]

        resources :'commerce-sidebar-apps', controller: :commerce_sidebar_apps, only: %i[index show create update destroy]
        resources :'automated-refund-order-subscription-sidebar-apps', controller: :commerce_sidebar_apps, only: %i[index show create update destroy]
        resources :'qbr-pdf-generator', controller: :qbr_pdf_generator, only: %i[index show create update destroy]
        resources :'r01-executive-support-sla-qbr-pdf-report-generator', controller: :qbr_pdf_generator, only: %i[index show create update destroy]

        resources :'sharded-sidekiq-pg-core', controller: :sharded_sidekiq_pg_core, only: %i[index show create update destroy]
        resources :'high-throughput-sharded-sidekiq-partitioned-pg-core', controller: :sharded_sidekiq_pg_core,
                                                                          only: %i[index show create update destroy]

        resources :'sovereign-residency', controller: :sovereign_residency, only: %i[index show create update destroy]
        resources :'sovereign-air-gapped-regional-data-residency-mode', controller: :sovereign_residency, only: %i[index show create update destroy]

        resources :'open-weight-model-registry', controller: :open_weight_model_registry, only: %i[index show create update destroy]
        resources :'open-weight-ai-model-research-registry', controller: :open_weight_model_registry, only: %i[index show create update destroy]

        resources :'autonomous-nl-execution', controller: :autonomous_nl_execution, only: %i[index show create update destroy]
        resources :'autonomous-natural-language-ai-execution', controller: :autonomous_nl_execution, only: %i[index show create update destroy]
      end
    end
  end

  if ChatwootApp.enterprise?
    namespace :enterprise, defaults: { format: 'json' } do
      namespace :api do
        namespace :v1 do
          resources :accounts do
            member do
              post :reconnect_shopify, to: 'shopify#reconnect_shopify'
              get :billing_summary
              post :checkout
              post :subscription
              post :select_billing_currency
              get :limits
              post :toggle_deletion
              post :topup_checkout
              get :topup_options
              get :legal_compliance
            end
          end
        end
      end

      post 'webhooks/stripe', to: 'webhooks/stripe#process_payload'
      post 'webhooks/firecrawl', to: 'webhooks/firecrawl#process_payload'
    end
  end

  # ----------------------------------------------------------------------
  # Routes for platform APIs
  namespace :platform, defaults: { format: 'json' } do
    namespace :api do
      namespace :v1 do
        resources :users, only: [:create, :show, :update, :destroy] do
          member do
            get :login
            post :token
          end
        end
        resources :agent_bots, only: [:index, :create, :show, :update, :destroy] do
          delete :avatar, on: :member
        end
        resources :accounts, only: [:index, :create, :show, :update, :destroy] do
          resources :account_users, only: [:index, :create] do
            collection do
              delete :destroy
            end
          end
          resources :email_channel_migrations, only: [:create]
        end
      end
    end
  end

  # ----------------------------------------------------------------------
  # Routes for inbox APIs Exposed to contacts
  namespace :public, defaults: { format: 'json' } do
    namespace :api do
      namespace :v1 do
        resources :inboxes do
          scope module: :inboxes do
            resources :contacts, only: [:create, :show, :update] do
              resources :conversations, only: [:index, :create, :show] do
                member do
                  post :toggle_status
                  post :toggle_typing
                  post :update_last_seen
                end

                resources :messages, only: [:index, :create, :update]
              end
            end
          end
        end

        resources :csat_survey, only: [:show, :update]
      end
    end
  end

  get 'hc/:slug', to: 'public/api/v1/portals#show'
  get 'hc/:slug/sitemap.xml', to: 'public/api/v1/portals#sitemap'
  get 'hc/:slug/:locale', to: 'public/api/v1/portals#show', as: :public_portal_locale
  get 'hc/:slug/:locale/search', to: 'public/api/v1/portals/search#index', as: :portal_search
  get 'hc/:slug/:locale/articles', to: 'public/api/v1/portals/articles#index'
  get 'hc/:slug/:locale/categories', to: 'public/api/v1/portals/categories#index'
  get 'hc/:slug/:locale/categories/:category_slug', to: 'public/api/v1/portals/categories#show', as: :public_portal_category
  get 'hc/:slug/:locale/categories/:category_slug/articles', to: 'public/api/v1/portals/articles#index'
  get 'hc/:slug/articles/:article_slug.png', to: 'public/api/v1/portals/articles#tracking_pixel'
  get 'hc/:slug/articles/:article_slug.md', to: 'public/api/v1/portals/articles#show_markdown', as: :public_portal_article_markdown,
                                            defaults: { format: :md }
  get 'hc/:slug/articles/:article_slug', to: 'public/api/v1/portals/articles#show', as: :public_portal_article

  # ----------------------------------------------------------------------
  # Used in mailer templates
  scope path: 'app', as: 'app' do
    resources :accounts, only: [:show] do
      resources :conversations, only: [:show]
    end
  end

  # ----------------------------------------------------------------------
  # Routes for channel integrations
  mount Integrations::Facebook::WebhookServer, at: 'bot'
  get 'webhooks/twitter', to: 'api/v1/webhooks#twitter_crc'
  post 'webhooks/twitter', to: 'api/v1/webhooks#twitter_events'
  post 'webhooks/line/:line_channel_id', to: 'webhooks/line#process_payload'
  post 'webhooks/telegram/:bot_token', to: 'webhooks/telegram#process_payload'
  post 'webhooks/sms/:phone_number', to: 'webhooks/sms#process_payload'
  get 'webhooks/whatsapp/:phone_number', to: 'webhooks/whatsapp#verify'
  post 'webhooks/whatsapp/:phone_number', to: 'webhooks/whatsapp#process_payload'
  get 'webhooks/instagram', to: 'webhooks/instagram#verify'
  post 'webhooks/instagram', to: 'webhooks/instagram#events'
  post 'webhooks/tiktok', to: 'webhooks/tiktok#events'
  post 'webhooks/shopify/accounts/:account_id', to: 'webhooks/shopify#events'
  post 'webhooks/stripe_app', to: 'webhooks/stripe_app#events'
  post 'webhooks/shopify', to: 'webhooks/shopify#events'

  namespace :twitter do
    resource :callback, only: [:show]
  end

  namespace :stripe do
    resource :callback, only: [:show]
  end
  namespace :linear do
    resource :callback, only: [:show]
  end

  namespace :shopify do
    get 'accounts/:account_id/callback', to: 'custom_callbacks#show'
    resource :callback, only: [:show]
  end

  namespace :twilio do
    resources :callback, only: [:create]
    resources :delivery_status, only: [:create]

    if ChatwootApp.enterprise?
      post 'voice/call/:phone', to: 'voice#call_twiml', as: :voice_call
      get 'voice/wait/:phone', to: 'voice#wait_twiml', as: :voice_wait
      get 'voice/resume/:phone', to: 'voice#resume_twiml', as: :voice_resume
      post 'voice/status/:phone', to: 'voice#status', as: :voice_status
      post 'voice/conference_status/:phone', to: 'voice#conference_status', as: :voice_conference_status
      post 'voice/recording_status/:phone', to: 'voice#recording_status', as: :voice_recording_status
    end
  end

  get 'microsoft/callback', to: 'microsoft/callbacks#show'
  get 'google/callback', to: 'google/callbacks#show'
  get 'instagram/callback', to: 'instagram/callbacks#show'
  get 'tiktok/callback', to: 'tiktok/callbacks#show'
  get 'notion/callback', to: 'notion/callbacks#show'
  get 'captain/mcp/callback', to: 'captain/mcp_callbacks#show' if ChatwootApp.enterprise?
  # ----------------------------------------------------------------------
  # Routes for external service verifications
  get '.well-known/assetlinks.json' => 'android_app#assetlinks'
  get '.well-known/apple-app-site-association' => 'apple_app#site_association'
  get '.well-known/microsoft-identity-association.json' => 'microsoft#identity_association'
  get '.well-known/cf-custom-hostname-challenge/:id', to: 'custom_domains#verify'

  # ----------------------------------------------------------------------
  # Internal Monitoring Routes
  require 'sidekiq/web'
  require 'sidekiq/cron/web'

  devise_for :super_admins, path: 'super_admin', controllers: { sessions: 'super_admin/devise/sessions' },
                            skip: [:passwords, :registrations, :confirmations]
  devise_scope :super_admin do
    get 'super_admin/logout', to: 'super_admin/devise/sessions#destroy'
    namespace :super_admin do
      root to: 'dashboard#index'

      resource :app_config, only: [:show, :create]
      resource :user_diagnostics, only: [:show, :create] do
        post :destroy_subscriptions, on: :collection
      end

      # order of resources affect the order of sidebar navigation in super admin
      resources :accounts, only: [:index, :new, :create, :show, :edit, :update, :destroy] do
        post :seed, on: :member
        post :reset_cache, on: :member
      end
      resources :users, only: [:index, :new, :create, :show, :edit, :update, :destroy] do
        delete :avatar, on: :member, action: :destroy_avatar
        post :resend_confirmation, on: :member
        post :impersonate, on: :member
        post :impersonation_link, on: :member
        post :check_email_suppression, on: :member
        post :clear_email_suppression, on: :member
        post :send_test_email, on: :member
      end

      resources :access_tokens, only: [:index, :show]
      resources :installation_configs, only: [:index, :new, :create, :show, :edit, :update]
      resources :agent_bots, only: [:index, :new, :create, :show, :edit, :update, :destroy] do
        delete :avatar, on: :member, action: :destroy_avatar
      end
      resources :platform_apps, only: [:index, :new, :create, :show, :edit, :update, :destroy]
      resources :platform_banners
      resource :instance_status, only: [:show]

      resources :search, only: [] do
        collection do
          get :accounts
          get :users
        end
      end

      resource :settings, only: [:show] do
        get :refresh, on: :collection
      end

      # resources that doesn't appear in primary navigation in super admin
      resources :account_users, only: [:new, :create, :show, :destroy]
    end
    authenticated :super_admin do
      mount Sidekiq::Web => '/monitoring/sidekiq'
    end
  end

  namespace :installation do
    get 'onboarding', to: 'onboarding#index'
    post 'onboarding', to: 'onboarding#create'
  end

  # ---------------------------------------------------------------------
  # Routes for swagger docs
  get '/swagger/*path', to: 'swagger#respond'
  get '/swagger', to: 'swagger#respond'

  # ----------------------------------------------------------------------
  # Routes for testing
  resources :widget_tests, only: [:index] unless Rails.env.production?
end
