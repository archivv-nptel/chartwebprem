require 'rails_helper'

RSpec.describe Chartwebprem::Batch1::F05CrmSidebar, type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:tenant_a) { account.id.to_s }
  let(:tenant_b) { create(:account).id.to_s }
  let(:actor_id) { admin.id }
  let(:signing_secret) { SecureRandom.hex(32) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: 'R21-F05', signing_secret: signing_secret)
  end
  let(:service) do
    described_class.new(repo: repo, signing_secret_provider: -> { signing_secret })
  end
  let(:acyclic_rules) do
    {
      'nodes' => [
        { 'id' => 'load_tier', 'action' => 'enrich', 'condition_key' => 'tier', 'condition_equals' => 'enterprise' },
        { 'id' => 'redact_pii', 'action' => 'redact' },
        { 'id' => 'allow_view', 'action' => 'allow' }
      ],
      'edges' => [
        { 'from' => 'load_tier', 'to' => 'redact_pii' },
        { 'from' => 'redact_pii', 'to' => 'allow_view' }
      ]
    }
  end

  it 'creates, reads, lists, updates, and deletes CRM account context profiles' do
    created = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_100',
      fields: { 'tier' => 'enterprise', 'tax_id' => 'US-99-123456' }, rules: acyclic_rules
    )
    profile_id = created[:profile][:id]
    expect(created[:cloud_event]).to include('specversion' => '1.0', 'type' => described_class::CLOUD_EVENT_TYPE)

    fetched = service.get_profile(tenant_id: tenant_a, id: profile_id, decrypt_sensitive: true)
    expect(fetched).to include(account_ref: 'acct_100', decrypted_fields: { 'tax_id' => 'US-99-123456' })

    list = service.list_profiles(tenant_id: tenant_a)
    expect(list[:profiles].map { |p| p[:id] }).to include(profile_id)

    updated = service.update_profile(
      tenant_id: tenant_a, actor_id: actor_id, id: profile_id,
      expected_version: 1, fields: { 'tier' => 'strategic' }
    )
    expect(updated[:profile][:version]).to eq(2)
    expect(updated[:profile][:fields]['tier']).to eq('strategic')

    deleted = service.delete_profile(tenant_id: tenant_a, actor_id: actor_id, id: profile_id)
    expect(deleted).to include(deleted: true, usage_total: 2)
  end

  it 'evaluates DAG rules in topological order' do
    created = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_dag',
      fields: { 'tier' => 'enterprise' }, rules: acyclic_rules
    )
    result = service.evaluate_rules(
      tenant_id: tenant_a, actor_id: actor_id,
      id: created[:profile][:id], context: { 'tier' => 'enterprise' }
    )
    expect(result[:evaluation_order]).to eq(%w[load_tier redact_pii allow_view])
    expect(result[:matched_rules].map { |r| r['id'] }).to eq(%w[load_tier redact_pii allow_view])
    expect(result[:decision]).to eq('allow')
    expect(result[:digest_verified]).to be(true)
  end

  it 'rejects cyclic DAG rules with ValidationError' do
    cyclic_rules = {
      'nodes' => [
        { 'id' => 'a', 'action' => 'allow' },
        { 'id' => 'b', 'action' => 'enrich' }
      ],
      'edges' => [
        { 'from' => 'a', 'to' => 'b' },
        { 'from' => 'b', 'to' => 'a' }
      ]
    }
    expect do
      service.create_profile(
        tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_cycle', rules: cyclic_rules
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Cycle detected/)
  end

  it 'fails closed on unknown rule actions' do
    bad_rules = { 'nodes' => [{ 'id' => 'x', 'action' => 'sudo_exec' }], 'edges' => [] }
    expect do
      service.create_profile(
        tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_bad', rules: bad_rules
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Unsupported rule action/)
  end

  it 'verifies HMAC-SHA256 digest and fails closed when payload is tampered' do
    created = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_hmac',
      fields: { 'tier' => 'standard' }, rules: acyclic_rules
    )
    profile_id = created[:profile][:id]
    row = Chartwebprem::StateRecord.find(profile_id)
    tampered = row.payload.deep_dup
    tampered['fields']['tier'] = 'vip_forged'
    row.update!(payload: tampered)

    expect do
      service.get_profile(tenant_id: tenant_a, id: profile_id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /Digest verification failed/)
  end

  it 'encrypts sensitive fields with AES-256-GCM at rest and decrypts on demand' do
    created = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_enc',
      fields: { 'billing_email' => 'secret@meridian.example', 'region' => 'IN' }
    )
    raw = Chartwebprem::StateRecord.find(created[:profile][:id]).payload.to_json
    expect(raw).not_to include('secret@meridian.example')
    expect(raw).to include('AES-256-GCM')

    fetched = service.get_profile(tenant_id: tenant_a, id: created[:profile][:id], decrypt_sensitive: true)
    expect(fetched[:decrypted_fields]['billing_email']).to eq('secret@meridian.example')
  end

  it 'verifies clean audit chain and detects tampered audit entries' do
    created = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_audit', rules: acyclic_rules
    )
    service.evaluate_rules(tenant_id: tenant_a, actor_id: actor_id, id: created[:profile][:id], context: {})

    clean = service.verify_audit_chain(tenant_id: tenant_a)
    expect(clean[:valid]).to be(true)
    expect(clean[:checked]).to eq(2)

    entry = Chartwebprem::AuditChainEntry.find_by!(tenant_id: tenant_a)
    expect { entry.update!(action: 'tampered_op') }.to raise_error(ActiveRecord::ReadOnlyRecord)
    sql = Chartwebprem::AuditChainEntry.sanitize_sql_array(['UPDATE chartwebprem_audit_chains SET action = ? WHERE id = ?', 'tampered_op', entry.id])
    Chartwebprem::AuditChainEntry.connection.execute(sql)

    tampered = service.verify_audit_chain(tenant_id: tenant_a)
    expect(tampered[:valid]).to be(false)
    expect(tampered[:reason]).to eq('entry_hash_mismatch')
  end

  it 'replays identical profile for matching Idempotency-Key' do
    first = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_idem', fields: { 'tax_id' => 'private' }, idempotency_key: 'idem-key-123'
    )
    second = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_idem', fields: { 'tax_id' => 'private' }, idempotency_key: 'idem-key-123'
    )
    expect(second[:profile][:id]).to eq(first[:profile][:id])
  end

  it 'raises ConflictError on stale expected_version optimistic locking' do
    created = service.create_profile(tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_lock')
    service.update_profile(
      tenant_id: tenant_a, actor_id: actor_id, id: created[:profile][:id],
      expected_version: 1, fields: { 'step' => 'two' }
    )
    expect do
      service.update_profile(
        tenant_id: tenant_a, actor_id: actor_id, id: created[:profile][:id],
        expected_version: 1, fields: { 'step' => 'stale' }
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'enforces strict cross-tenant isolation' do
    created = service.create_profile(tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_iso')
    expect do
      service.get_profile(tenant_id: tenant_b, id: created[:profile][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'fails closed when signing secret is missing or too short' do
    weak_service = described_class.new(repo: repo, signing_secret_provider: -> { 'short' })
    expect do
      weak_service.create_profile(tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_sec')
    end.to raise_error(ArgumentError, /at least 32 bytes/)
  end
end
