# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch7/f33_i18n_compliance'

RSpec.describe Chartwebprem::Batch7::F33I18nCompliance do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f33_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) do
    described_class.new(
      repo: repo,
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'detects RTL for ar-SA and LTR for fr-FR with canonical SHA-256 and CloudEvents 1.0' do
    ar_res = service.create_bundle(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      locale: 'ar-SA',
      messages: { 'greeting' => 'مرحبا {name}', 'farewell' => 'مع السلامة' },
      region_policy: { 'data_residency' => 'sa-east-1' },
      idempotency_key: 'idem-f33-ar'
    )

    ar_payload = ar_res[:record][:payload]
    expect(ar_payload['direction']).to eq('rtl')
    expect(ar_payload['effective_locale']).to eq('ar-SA')
    expect(ar_payload['degraded_mode']).to be(false)
    expect(ar_payload['bundle_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(ar_res[:event]['specversion']).to eq('1.0')
    expect(ar_res[:event]['type']).to eq(described_class::EVENT_TYPE)

    fr_res = service.create_bundle(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      locale: 'fr-FR',
      messages: { 'greeting' => 'Bonjour {name}' }
    )
    expect(fr_res[:record][:payload]['direction']).to eq('ltr')
    expect(fr_res[:record][:payload]['effective_locale']).to eq('fr-FR')
  end

  it 'rejects unbalanced ICU braces and oversized bundles over MAX_BUNDLE_BYTES' do
    expect do
      service.create_bundle(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        locale: 'en-US',
        messages: { 'broken' => 'Hello {name' }
      )
    end.to raise_error(ArgumentError, /Unbalanced ICU braces/)

    expect do
      service.create_bundle(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        locale: 'en-US',
        messages: { 'extra' => 'Hello name}' }
      )
    end.to raise_error(ArgumentError, /Unbalanced ICU braces/)

    oversized = { 'blob' => 'x' * (described_class::MAX_BUNDLE_BYTES + 1) }
    expect do
      service.create_bundle(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        locale: 'en-US',
        messages: oversized
      )
    end.to raise_error(ArgumentError, /MAX_BUNDLE_BYTES/)
  end

  it 'falls back to en-US in degraded mode and enforces idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_bundle(
      tenant_id: 'acct-deg',
      actor_id: 'user-1',
      locale: 'ar-SA',
      messages: { 'greeting' => 'مرحبا' }
    )
    expect(deg[:record][:payload]['effective_locale']).to eq('en-US')
    expect(deg[:record][:payload]['direction']).to eq('ltr')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_bundle(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      locale: 'he-IL',
      messages: { 'greeting' => 'שלום {user}' },
      idempotency_key: 'idem-f33-1'
    )
    replay = service.create_bundle(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      locale: 'he-IL',
      messages: { 'greeting' => 'שלום {user}' },
      idempotency_key: 'idem-f33-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])
    expect(first[:record][:payload]['direction']).to eq('rtl')

    expect(service.list_bundles(tenant_id: 'acct-1').map { |r| r[:id] }).to include(first[:record][:id])

    expect do
      service.get_bundle(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_bundle(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      messages: { 'greeting' => 'שלום {user}!' }
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_bundle(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        messages: { 'greeting' => 'stale' }
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    expect(usage_before).to be > 0
    service.delete_bundle(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
