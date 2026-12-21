# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'sqlite3'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch1/f05_crm_sidebar'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch1::F05CrmSidebar do
  let(:signing_secret) { 's' * 40 }
  let(:tmpdir) { Dir.mktmpdir('r21_f05_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f05.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:service) do
    described_class.new(repo: repo, signing_secret_provider: -> { signing_secret })
  end
  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }
  let(:actor_id) { 'actor-001' }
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

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates, reads, lists, updates, and deletes CRM account context profiles' do
    created = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_100',
      fields: { 'tier' => 'enterprise', 'tax_id' => 'US-99-123456' }, rules: acyclic_rules
    )
    profile_id = created[:profile][:id]
    expect(created[:cloud_event]['specversion']).to eq('1.0')
    expect(created[:cloud_event]['type']).to eq(described_class::CLOUD_EVENT_TYPE)

    fetched = service.get_profile(tenant_id: tenant_a, id: profile_id, decrypt_sensitive: true)
    expect(fetched[:account_ref]).to eq('acct_100')
    expect(fetched[:decrypted_fields]['tax_id']).to eq('US-99-123456')

    list = service.list_profiles(tenant_id: tenant_a)
    expect(list[:profiles].map { |p| p[:id] }).to include(profile_id)

    updated = service.update_profile(
      tenant_id: tenant_a, actor_id: actor_id, id: profile_id,
      expected_version: 1, fields: { 'tier' => 'strategic' }
    )
    expect(updated[:profile][:version]).to eq(2)
    expect(updated[:profile][:fields]['tier']).to eq('strategic')

    deleted = service.delete_profile(tenant_id: tenant_a, actor_id: actor_id, id: profile_id)
    expect(deleted[:deleted]).to be(true)
    expect(deleted[:usage_total]).to eq(2)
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
    db = SQLite3::Database.new(sqlite_path)
    row = db.get_first_row('SELECT payload_json FROM chartwebprem_feature_states WHERE id = ?', [profile_id])
    tampered = JSON.parse(row[0])
    tampered['fields']['tier'] = 'vip_forged'
    db.execute('UPDATE chartwebprem_feature_states SET payload_json = ? WHERE id = ?', [JSON.generate(tampered), profile_id])
    db.close

    expect do
      service.get_profile(tenant_id: tenant_a, id: profile_id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /Digest verification failed/)
  end

  it 'encrypts sensitive fields with AES-256-GCM at rest and decrypts on demand' do
    created = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_enc',
      fields: { 'billing_email' => 'secret@meridian.example', 'region' => 'IN' }
    )
    db = SQLite3::Database.new(sqlite_path)
    raw = db.get_first_value('SELECT payload_json FROM chartwebprem_feature_states WHERE id = ?', [created[:profile][:id]])
    db.close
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

    db = SQLite3::Database.new(sqlite_path)
    db.execute("UPDATE chartwebprem_audit_chains SET action = 'tampered_op' WHERE tenant_id = ?", [tenant_a])
    db.close

    tampered = service.verify_audit_chain(tenant_id: tenant_a)
    expect(tampered[:valid]).to be(false)
    expect(tampered[:reason]).to eq('entry_hash_mismatch')
  end

  it 'replays identical profile for matching Idempotency-Key' do
    first = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_idem', idempotency_key: 'idem-key-123'
    )
    second = service.create_profile(
      tenant_id: tenant_a, actor_id: actor_id, account_ref: 'acct_idem', idempotency_key: 'idem-key-123'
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
