# frozen_string_literal: true

class Chartwebprem::CompositionRoot
  class MissingSecret < StandardError; end

  def self.signing_secret!
    secret = ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s
    raise MissingSecret if secret.strip.bytesize < Chartwebprem::AuthGuard::MIN_SECRET_BYTES

    secret
  end

  # Call only after Devise or AccessTokenAuthHelper has verified the user,
  # account access, token entitlements and MFA. Never select a user's first account.
  def self.build_auth_guard(account:)
    Chartwebprem::AuthGuard.new(
      token_lookup: lambda { |raw_token:, **|
        token = AccessToken.find_by(token: raw_token, owner_type: 'User')
        { actor_id: token.owner_id, tenant_id: account.id } if token
      },
      membership_lookup: lambda { |actor_id:, tenant_id:|
        next unless account.active? && account.id.to_s == tenant_id.to_s

        member = account.account_users.find_by(user_id: actor_id)
        { actor_id: member.user_id, tenant_id: member.account_id, roles: [member.role] } if member
      },
      signing_secret_provider: method(:signing_secret!)
    )
  end

  def self.retired_audit_keys!
    raw = ENV.fetch('CHARTWEBPREM_RETIRED_AUDIT_KEYS', '')
    return [] if raw.empty?

    JSON.parse(raw)
  rescue JSON::ParserError
    raise Chartwebprem::AuditSigner::InvalidKeyring
  end

  def self.build_sovereign(repo:, account:, user:)
    Chartwebprem::Batch7::F31SovereignBundle.new(repo: repo, account: account, user: user)
  end

  def self.build_vault(account:, membership:)
    raise Pundit::NotAuthorizedError unless membership&.account_id == account.id && membership.administrator?

    vault = Chartwebprem::Batch4::F18E2eeVault
    repo = Chartwebprem::Persistence::DomainRepository.new(account: account, user: membership.user, feature: vault::FEATURE_ID,
                                                           signing_secret: signing_secret!)
    vault.new(account: account, membership: membership, repo: repo)
  end

  def self.build_sso_scim(repo:, account:, user:)
    Chartwebprem::Batch6::F27SsoScim.new(repo: repo, account: account, user: user)
  end

  def self.build_collaboration(account:, user:, display_id:)
    Chartwebprem::Batch5::F22CrdtCollab.new(account: account, user: user, display_id: display_id)
  end

  def self.build_plugin_runtime(repo:, account:, user:)
    Chartwebprem::Batch7::F32PluginRuntime.new(repo: repo, account: account, user: user)
  end

  def self.build_archive(repo:, account:, actor_id:)
    Chartwebprem::Batch4::F17StoragePartitions.new(repo: repo, account: account, actor_id: actor_id)
  end

  def self.build_autonomous_agent(repo:, account:, user:)
    Chartwebprem::Batch7::F35AutonomousAgent.new(repo: repo, account: account, user: user)
  end

  def self.build_rollouts(account:, user:, repo:)
    Chartwebprem::Batch5::F25FeatureFlags.new(account: account, user: user, repo: repo)
  end

  def self.build_billing(repo:, account:, user:)
    Chartwebprem::Batch4::F20BillingEntitlements.new(repo: repo, account: account, user: user)
  end

  def self.build_ocr(account:, user:, repo:)
    pipeline = Chartwebprem::OcrPipeline.new(account.id)
    Chartwebprem::Batch6::F30NeuralOcr.new(account: account, user: user, repo: repo, pipeline: pipeline, secret: signing_secret!)
  end

  def self.build_lightrag(account:, user:, repo:)
    Chartwebprem::R42Context.new(account: account, user: user, repo: repo)
  end

  def self.build_edge_perf(repo:, account:, user:)
    Chartwebprem::Batch5::F21EdgePerf.new(repo: repo, account: account, user: user)
  end

  def self.build_i18n_compliance(repo:, account:, user:)
    Chartwebprem::Batch7::F33I18nCompliance.new(repo: repo, account: account, user: user)
  end

  def self.build_sdk_grants(repo:, tenant_id:, actor_id:)
    Chartwebprem::Batch4::F16SdkGrants.new(repo: repo, tenant_id: tenant_id, actor_id: actor_id)
  end

  def self.build_analytics(account:, user:, repo:)
    Chartwebprem::Batch5::F23EmbeddedAnalytics.new(account: account, user: user, repo: repo)
  end

  def self.build_exports(account:, user:, repo:)
    Chartwebprem::Batch5::F24PdfExport.new(account: account, user: user, repo: repo)
  end

  def self.build_voice(repo:, account:, user:)
    provider = Chartwebprem::VoiceProvider.new(account.id)
    Chartwebprem::Batch6::F29VoiceTts.new(repo: repo, account: account, user: user, provider: provider, secret: signing_secret!)
  end

  def self.build_email_edge(repo:, account:, user:, relay: Chartwebprem::R25Relay.new(account.id))
    Chartwebprem::Batch6::F26EmailEdge.new(repo: repo, account: account, user: user, relay: relay)
  end

  def self.delivery_owner(tenant, id, relay)
    account = Account.find(tenant)
    feature = Chartwebprem::Batch6::F26EmailEdge::FEATURE_ID
    row = Chartwebprem::StateRecord.find_by!(tenant_id: tenant, feature_id: "operations.#{feature}", id: id)
    user = account.account_users.administrator.find_by!(user_id: row.created_by).user
    repo = Chartwebprem::Persistence::DomainRepository.new(account: account, user: user, feature: feature, signing_secret: signing_secret!)
    build_email_edge(repo: repo, account: account, user: user, relay: relay)
  end

  def self.build_offline_pwa(repo:, account:, user:)
    Chartwebprem::Batch7::F34OfflinePwa.new(repo: repo, account: account, user: user)
  end

  def self.build_onboarding(account:, user:)
    importer = Chartwebprem::Batch4::F19OnboardingImporter
    repo = Chartwebprem::Persistence::DomainRepository.new(account: account, user: user, feature: importer::FEATURE_ID,
                                                           signing_secret: signing_secret!)
    importer.new(account: account, actor_id: user.id, repo: repo)
  end

  def self.build_repository(principal:, feature_id:)
    Chartwebprem::Persistence::ActiveRecordRepository.new(
      tenant_id: principal.tenant_id, actor_id: principal.actor_id, feature_id: feature_id,
      signing_secret: signing_secret!, retired_keys: retired_audit_keys!
    )
  end
end
