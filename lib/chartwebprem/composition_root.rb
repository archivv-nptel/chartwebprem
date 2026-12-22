# frozen_string_literal: true

require_relative '../chartwebprem'
require_relative 'runtime_primitives'
require_relative 'auth_guard'
require_relative 'persistence/active_record_repository'

module Chartwebprem
  # Production composition root wiring Chatwoot's real AccessToken + AccountUser DB tables,
  # validated CHARTWEBPREM_SIGNING_SECRET environment variable, and ActiveRecord persistence.
  class CompositionRoot
    def self.build_auth_guard(access_token_model: nil, account_user_model: nil, signing_secret_provider: nil)
      token_cls = access_token_model || (defined?(::AccessToken) ? ::AccessToken : nil)
      membership_cls = account_user_model || (defined?(::AccountUser) ? ::AccountUser : nil)

      Chartwebprem::AuthGuard.new(
        token_lookup: ->(raw_token:, token_sha256:) { lookup_access_token(token_cls, raw_token, token_sha256) },
        membership_lookup: ->(actor_id:, tenant_id:) { lookup_account_membership(membership_cls, actor_id, tenant_id) },
        signing_secret_provider: signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
      )
    end

    def self.build_repository(sqlite_path: nil)
      if defined?(::Chartwebprem::StateRecord)
        Chartwebprem::Persistence::ActiveRecordRepository.new(
          state_model: ::Chartwebprem::StateRecord,
          ledger_model: ::Chartwebprem::UsageLedger,
          idempotency_model: ::Chartwebprem::IdempotencyRecord,
          audit_model: ::Chartwebprem::AuditChainEntry
        )
      else
        Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path)
      end
    end

    def self.signing_secret!
      secret = ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s
      raise ArgumentError, 'CHARTWEBPREM_SIGNING_SECRET must be at least 32 bytes' if secret.bytesize < 32

      secret
    end

    def self.f01_service(repo: build_repository)
      require_relative 'batch1/f01_copilot_sidecar'
      Chartwebprem::Batch1::F01CopilotSidecar.new(repo: repo)
    end

    def self.f02_service(repo: build_repository)
      require_relative 'batch1/f02_omnichannel_inbox'
      Chartwebprem::Batch1::F02OmnichannelInbox.new(repo: repo)
    end

    def self.f03_service(repo: build_repository)
      require_relative 'batch1/f03_kb_deflection'
      Chartwebprem::Batch1::F03KbDeflection.new(repository: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f04_service(repo: build_repository)
      require_relative 'batch1/f04_sla_routing'
      Chartwebprem::Batch1::F04SlaRouting.new(repository: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f05_service(repo: build_repository)
      require_relative 'batch1/f05_crm_sidebar'
      Chartwebprem::Batch1::F05CrmSidebar.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f06_service(repo: build_repository)
      require_relative 'batch2/f06_voice_escalation'
      Chartwebprem::Batch2::F06VoiceEscalation.new(repo: repo)
    end

    def self.f07_service(repo: build_repository)
      require_relative 'batch2/f07_csat_nps_handoff'
      Chartwebprem::Batch2::F07CsatNpsHandoff.new(repo: repo)
    end

    def self.f08_service(repo: build_repository)
      require_relative 'batch2/f08_multi_brand_portal'
      Chartwebprem::Batch2::F08MultiBrandPortal.new(repo: repo)
    end

    def self.f09_service(repo: build_repository)
      require_relative 'batch2/f09_rebac_tenant_isolation'
      Chartwebprem::Batch2::F09RebacTenantIsolation.new(repo: repo)
    end

    def self.f10_service(repo: build_repository)
      require_relative 'batch2/f10_ai_router_dlp'
      Chartwebprem::Batch2::F10AiRouterDlp.new(repo: repo)
    end

    def self.f11_service(repo: build_repository)
      require_relative 'batch3/f11_telemetry_slo'
      Chartwebprem::Batch3::F11TelemetrySlo.new(repo: repo)
    end

    def self.f12_service(repo: build_repository)
      require_relative 'batch3/f12_mcp_gateway'
      Chartwebprem::Batch3::F12McpGateway.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f13_service(repo: build_repository)
      require_relative 'batch3/f13_cloudevents_bridge'
      Chartwebprem::Batch3::F13CloudeventsBridge.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f14_service(repo: build_repository)
      require_relative 'batch3/f14_hybrid_search'
      Chartwebprem::Batch3::F14HybridSearch.new(repo: repo)
    end

    def self.f15_service(repo: build_repository)
      require_relative 'batch3/f15_ci_quality_suite'
      Chartwebprem::Batch3::F15CiQualitySuite.new(repo: repo)
    end

    def self.f16_service(repo: build_repository)
      require_relative 'batch4/f16_sdk_grants'
      Chartwebprem::Batch4::F16SdkGrants.new(repo: repo)
    end

    def self.f17_service(repo: build_repository)
      require_relative 'batch4/f17_storage_partitions'
      Chartwebprem::Batch4::F17StoragePartitions.new(repo: repo)
    end

    def self.f18_service(repo: build_repository)
      require_relative 'batch4/f18_e2ee_vault'
      Chartwebprem::Batch4::F18E2eeVault.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f19_service(repo: build_repository)
      require_relative 'batch4/f19_onboarding_importer'
      Chartwebprem::Batch4::F19OnboardingImporter.new(repo: repo)
    end

    def self.f20_service(repo: build_repository)
      require_relative 'batch4/f20_billing_entitlements'
      Chartwebprem::Batch4::F20BillingEntitlements.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f21_service(repo: build_repository)
      require_relative 'batch5/f21_edge_perf'
      Chartwebprem::Batch5::F21EdgePerf.new(repo: repo)
    end

    def self.f22_service(repo: build_repository)
      require_relative 'batch5/f22_crdt_collab'
      Chartwebprem::Batch5::F22CrdtCollab.new(repo: repo)
    end

    def self.f23_service(repo: build_repository)
      require_relative 'batch5/f23_embedded_analytics'
      Chartwebprem::Batch5::F23EmbeddedAnalytics.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f24_service(repo: build_repository)
      require_relative 'batch5/f24_pdf_export'
      Chartwebprem::Batch5::F24PdfExport.new(repo: repo)
    end

    def self.f25_service(repo: build_repository)
      require_relative 'batch5/f25_feature_flags'
      Chartwebprem::Batch5::F25FeatureFlags.new(repo: repo)
    end

    def self.f26_service(repo: build_repository)
      require_relative 'batch6/f26_email_edge'
      Chartwebprem::Batch6::F26EmailEdge.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f27_service(repo: build_repository)
      require_relative 'batch6/f27_sso_scim'
      Chartwebprem::Batch6::F27SsoScim.new(repo: repo)
    end

    def self.f28_service(repo: build_repository)
      require_relative 'batch6/f28_lightrag_graph'
      Chartwebprem::Batch6::F28LightragGraph.new(repo: repo)
    end

    def self.f29_service(repo: build_repository)
      require_relative 'batch6/f29_voice_tts'
      Chartwebprem::Batch6::F29VoiceTts.new(repo: repo)
    end

    def self.f30_service(repo: build_repository)
      require_relative 'batch6/f30_neural_ocr'
      Chartwebprem::Batch6::F30NeuralOcr.new(repo: repo)
    end

    def self.f31_service(repo: build_repository)
      require_relative 'batch7/f31_sovereign_bundle'
      Chartwebprem::Batch7::F31SovereignBundle.new(repo: repo)
    end

    def self.f32_service(repo: build_repository)
      require_relative 'batch7/f32_plugin_runtime'
      Chartwebprem::Batch7::F32PluginRuntime.new(repo: repo)
    end

    def self.f33_service(repo: build_repository)
      require_relative 'batch7/f33_i18n_compliance'
      Chartwebprem::Batch7::F33I18nCompliance.new(repo: repo)
    end

    def self.f34_service(repo: build_repository)
      require_relative 'batch7/f34_offline_pwa'
      Chartwebprem::Batch7::F34OfflinePwa.new(repo: repo)
    end

    def self.f35_service(repo: build_repository)
      require_relative 'batch7/f35_autonomous_agent'
      Chartwebprem::Batch7::F35AutonomousAgent.new(repo: repo)
    end

    def self.f36_service(repo: build_repository)
      require_relative 'batch8/f36_multi_region'
      Chartwebprem::Batch8::F36MultiRegion.new(repo: repo)
    end

    def self.f37_service(repo: build_repository)
      require_relative 'batch8/f37_federation_marketplace'
      Chartwebprem::Batch8::F37FederationMarketplace.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f38_service(repo: build_repository)
      require_relative 'batch8/f38_standalone_web'
      Chartwebprem::Batch8::F38StandaloneWeb.new(repo: repo)
    end

    def self.f39_service(repo: build_repository)
      require_relative 'batch8/f39_desktop_app'
      Chartwebprem::Batch8::F39DesktopApp.new(repo: repo)
    end

    def self.f40_service(repo: build_repository)
      require_relative 'batch8/f40_platform_integration'
      Chartwebprem::Batch8::F40PlatformIntegration.new(repo: repo)
    end

    def self.f41_service(repo: build_repository)
      require_relative 'batch9/f41_mcp_action_engine'
      Chartwebprem::Batch9::F41McpActionEngine.new(repo: repo)
    end

    def self.f42_service(repo: build_repository)
      require_relative 'batch9/f42_replay_simulator'
      Chartwebprem::Batch9::F42ReplaySimulator.new(repo: repo)
    end

    def self.f43_service(repo: build_repository)
      require_relative 'batch9/f43_frustration_gate'
      Chartwebprem::Batch9::F43FrustrationGate.new(repo: repo)
    end

    def self.f44_service(repo: build_repository)
      require_relative 'batch9/f44_citation_guard'
      Chartwebprem::Batch9::F44CitationGuard.new(repo: repo)
    end

    def self.f45_service(repo: build_repository)
      require_relative 'batch9/f45_data_collector_cards'
      Chartwebprem::Batch9::F45DataCollectorCards.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f46_service(repo: build_repository)
      require_relative 'batch10/f46_reopen_guard'
      Chartwebprem::Batch10::F46ReopenGuard.new(repo: repo)
    end

    def self.f47_service(repo: build_repository)
      require_relative 'batch10/f47_shared_channel_hub'
      Chartwebprem::Batch10::F47SharedChannelHub.new(repo: repo, signing_secret_provider: -> { signing_secret! })
    end

    def self.f48_service(repo: build_repository)
      require_relative 'batch10/f48_side_conversation_escalation'
      Chartwebprem::Batch10::F48SideConversationEscalation.new(repo: repo)
    end

    def self.f49_service(repo: build_repository)
      require_relative 'batch10/f49_collision_lock'
      Chartwebprem::Batch10::F49CollisionLock.new(repo: repo)
    end

    def self.f50_service(repo: build_repository)
      require_relative 'batch10/f50_customer_portal'
      Chartwebprem::Batch10::F50CustomerPortal.new(repo: repo)
    end

    def self.f51_service(repo: build_repository)
      require_relative 'batch11/f51_revenue_sla_engine'
      Chartwebprem::Batch11::F51RevenueSlaEngine.new(repo: repo)
    end

    def self.f52_service(repo: build_repository)
      require_relative 'batch11/f52_business_hours_sla_clock'
      Chartwebprem::Batch11::F52BusinessHoursSlaClock.new(repo: repo)
    end

    def self.f53_service(repo: build_repository)
      require_relative 'batch11/f53_skills_routing_engine'
      Chartwebprem::Batch11::F53SkillsRoutingEngine.new(repo: repo)
    end

    def self.f54_service(repo: build_repository)
      require_relative 'batch11/f54_predictive_sla_swarm'
      Chartwebprem::Batch11::F54PredictiveSlaSwarm.new(repo: repo)
    end

    def self.f55_service(repo: build_repository)
      require_relative 'batch11/f55_whatsapp_cost_optimizer'
      Chartwebprem::Batch11::F55WhatsappCostOptimizer.new(repo: repo)
    end

    def self.f56_service(repo: build_repository)
      require_relative 'batch12/f56_social_dm_bridge'
      Chartwebprem::Batch12::F56SocialDmBridge.new(repo: repo)
    end

    def self.f57_service(repo: build_repository)
      require_relative 'batch12/f57_email_edge_bridge'
      Chartwebprem::Batch12::F57EmailEdgeBridge.new(repo: repo)
    end

    def self.f58_service(repo: build_repository)
      require_relative 'batch12/f58_outage_banner_deflection'
      Chartwebprem::Batch12::F58OutageBannerDeflection.new(repo: repo)
    end

    def self.f59_service(repo: build_repository)
      require_relative 'batch12/f59_voice_warm_handoff'
      Chartwebprem::Batch12::F59VoiceWarmHandoff.new(repo: repo)
    end

    def self.f60_service(repo: build_repository)
      require_relative 'batch12/f60_multilingual_translation'
      Chartwebprem::Batch12::F60MultilingualTranslation.new(repo: repo)
    end

    def self.f61_service(repo: build_repository)
      require_relative 'batch13/f61_cobrowse_session_replay'
      Chartwebprem::Batch13::F61CobrowseSessionReplay.new(repo: repo)
    end

    def self.f62_service(repo: build_repository)
      require_relative 'batch13/f62_callback_booking_card'
      Chartwebprem::Batch13::F62CallbackBookingCard.new(repo: repo)
    end

    def self.f63_service(repo: build_repository)
      require_relative 'batch13/f63_ai_qa_scorecard'
      Chartwebprem::Batch13::F63AiQaScorecard.new(repo: repo)
    end

    def self.f64_service(repo: build_repository)
      require_relative 'batch13/f64_inferred_csat_ces'
      Chartwebprem::Batch13::F64InferredCsatCes.new(repo: repo)
    end

    def self.f65_service(repo: build_repository)
      require_relative 'batch13/f65_voc_insight_miner'
      Chartwebprem::Batch13::F65VocInsightMiner.new(repo: repo)
    end

    def self.f66_service(repo: build_repository)
      require_relative 'batch14/f66_prompt_ab_experimentation'
      Chartwebprem::Batch14::F66PromptAbExperimentation.new(repo: repo)
    end

    def self.f67_service(repo: build_repository)
      require_relative 'batch14/f67_knowledge_gap_drafter'
      Chartwebprem::Batch14::F67KnowledgeGapDrafter.new(repo: repo)
    end

    def self.f68_service(repo: build_repository)
      require_relative 'batch14/f68_geo_help_center'
      Chartwebprem::Batch14::F68GeoHelpCenter.new(repo: repo)
    end

    def self.f69_service(repo: build_repository)
      require_relative 'batch14/f69_multibrand_help_centers'
      Chartwebprem::Batch14::F69MultibrandHelpCenters.new(repo: repo)
    end

    def self.f70_service(repo: build_repository)
      require_relative 'batch14/f70_troubleshooter_trees'
      Chartwebprem::Batch14::F70TroubleshooterTrees.new(repo: repo)
    end

    def self.f71_service(repo: build_repository)
      require_relative 'batch15/f71_pii_pci_redaction_vault'
      Chartwebprem::Batch15::F71PiiPciRedactionVault.new(repo: repo)
    end

    def self.f72_service(repo: build_repository)
      require_relative 'batch15/f72_rebac_custom_roles'
      Chartwebprem::Batch15::F72RebacCustomRoles.new(repo: repo)
    end

    def self.f73_service(repo: build_repository)
      require_relative 'batch15/f73_support_mcp_server'
      Chartwebprem::Batch15::F73SupportMcpServer.new(repo: repo)
    end

    def self.f74_service(repo: build_repository)
      require_relative 'batch15/f74_one_click_migrator'
      Chartwebprem::Batch15::F74OneClickMigrator.new(repo: repo)
    end

    def self.f75_service(repo: build_repository)
      require_relative 'batch15/f75_commerce_sidebar_apps'
      Chartwebprem::Batch15::F75CommerceSidebarApps.new(repo: repo)
    end

    def self.f76_service(repo: build_repository)
      require_relative 'batch16/f76_qbr_pdf_generator'
      Chartwebprem::Batch16::F76QbrPdfGenerator.new(repo: repo)
    end

    def self.f77_service(repo: build_repository)
      require_relative 'batch16/f77_sharded_sidekiq_pg_core'
      Chartwebprem::Batch16::F77ShardedSidekiqPgCore.new(repo: repo)
    end

    def self.f78_service(repo: build_repository)
      require_relative 'batch16/f78_sovereign_residency'
      Chartwebprem::Batch16::F78SovereignResidency.new(repo: repo)
    end

    def self.f79_service(repo: build_repository)
      require_relative 'batch16/f79_open_weight_model_registry'
      Chartwebprem::Batch16::F79OpenWeightModelRegistry.new(repo: repo)
    end

    def self.f80_service(repo: build_repository)
      require_relative 'batch16/f80_autonomous_nl_execution'
      Chartwebprem::Batch16::F80AutonomousNlExecution.new(repo: repo)
    end

    def self.lookup_access_token(token_cls, raw_token, _token_sha256)
      return nil unless token_cls

      record = token_cls.find_by(token: raw_token)
      return nil unless record&.owner_id

      account_id = record.owner.respond_to?(:account_users) ? record.owner.account_users.first&.account_id : nil
      { actor_id: record.owner_id.to_s, tenant_id: account_id.to_s }
    end

    def self.lookup_account_membership(membership_cls, actor_id, tenant_id)
      return nil unless membership_cls

      query = { user_id: actor_id }
      query[:account_id] = tenant_id unless tenant_id.to_s.strip.empty?
      membership = membership_cls.find_by(query)
      return nil unless membership

      {
        actor_id: membership.user_id.to_s,
        tenant_id: membership.account_id.to_s,
        roles: [membership.role.to_s]
      }
    end
  end
end
