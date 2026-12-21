# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch9/f45_data_collector_cards'

RSpec.describe Chartwebprem::Batch9::F45DataCollectorCards do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f45_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:signing_secret) { SecureRandom.hex(32) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) do
    described_class.new(
      repo: repo,
      signing_secret_provider: -> { signing_secret },
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'computes missing slots, encrypts PII fields with AES-256-GCM, and decrypts round-trip' do
    ssn = '123-45-6789'
    res = service.create_card(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      required_fields: %w[full_name ssn email],
      submitted_fields: { 'full_name' => 'Ada Lovelace', 'ssn' => ssn },
      pii_fields: %w[ssn],
      idempotency_key: 'idem-f45-1'
    )

    payload = res[:record][:payload]
    expect(payload['missing_fields']).to eq(%w[email])
    expect(payload['complete']).to be(false)
    expect(payload['render_mode']).to eq('interactive_card')
    expect(payload['degraded_mode']).to be(false)
    expect(JSON.generate(payload)).not_to include(ssn)
    expect(payload['submitted_fields']).not_to have_key('ssn')

    encrypted_blob = payload['encrypted_pii_fields']['ssn']
    expect(encrypted_blob['alg']).to eq('AES-256-GCM')
    expect(encrypted_blob.keys).to include('iv', 'tag', 'ct')
    expect(service.decrypt_pii_field(encrypted_blob)).to eq(ssn)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects empty required_fields with ArgumentError' do
    expect do
      service.create_card(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        required_fields: []
      )
    end.to raise_error(ArgumentError, /non-empty/)
  end

  it 'switches to conversational_text_fallback when tenant is degraded' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_card(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      required_fields: %w[email],
      submitted_fields: {}
    )

    expect(deg[:record][:payload]['render_mode']).to eq('conversational_text_fallback')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)
  end

  it 'enforces idempotency, cross-tenant isolation, optimistic locking, and immutable usage' do
    first = service.create_card(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      required_fields: %w[full_name email],
      submitted_fields: { 'full_name' => 'Grace Hopper' },
      pii_fields: %w[email],
      idempotency_key: 'idem-card-1'
    )
    replay = service.create_card(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      required_fields: %w[full_name email],
      submitted_fields: { 'full_name' => 'Grace Hopper' },
      pii_fields: %w[email],
      idempotency_key: 'idem-card-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_card(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_card(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: 1,
      submitted_fields: { 'email' => 'grace@example.com' }
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['missing_fields']).to eq([])
    expect(updated[:record][:payload]['complete']).to be(true)
    expect(JSON.generate(updated[:record][:payload])).not_to include('grace@example.com')
    expect(service.decrypt_pii_field(updated[:record][:payload]['encrypted_pii_fields']['email'])).to eq('grace@example.com')

    expect do
      service.update_card(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 1,
        submitted_fields: { 'full_name' => 'Stale Update' }
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_card(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
