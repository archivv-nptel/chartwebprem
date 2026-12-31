# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch13/f65_voc_insight_miner'

RSpec.describe Chartwebprem::Batch13::F65VocInsightMiner do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f65_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'anonymizes customer email in quote and computes ARR-weighted priority score' do
    res = service.create_insight(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      canonical_theme: 'sso_timeout',
      category: 'bug',
      raw_quote: 'Contact alice.smith@example.com — SSO login times out on Safari.',
      linked_arr_usd: 25_000,
      mention_count: 3,
      idempotency_key: 'idem-f65-1'
    )

    payload = res[:record][:payload]
    expect(payload).not_to have_key('raw_quote')
    expect(payload['anonymized_quote']).to eq('Contact [REDACTED_EMAIL] — SSO login times out on Safari.')
    expect(payload['arr_priority_score']).to eq(75.0)
    expect(payload['clustering_mode']).to eq('r24_semantic_cluster')
    expect(payload['degraded_mode']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects invalid category with ArgumentError' do
    expect do
      service.create_insight(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        canonical_theme: 'misc_feedback',
        category: 'unsupported_cat',
        raw_quote: 'Some quote',
        linked_arr_usd: 1000
      )
    end.to raise_error(ArgumentError, /Unsupported category/)
  end

  it 'uses canonical_tag_only clustering in degraded mode' do
    degraded_registry.set('acct-deg', true)
    res = service.create_insight(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      canonical_theme: 'export_csv_slow',
      category: 'ux_friction',
      raw_quote: 'CSV export takes 3 minutes for bob@corp.io.',
      linked_arr_usd: 12_000,
      mention_count: 2
    )

    payload = res[:record][:payload]
    expect(payload['clustering_mode']).to eq('canonical_tag_only')
    expect(payload['degraded_mode']).to be(true)
    expect(payload['anonymized_quote']).not_to include('bob@corp.io')
    expect(payload['arr_priority_score']).to eq(24.0)
  end

  it 'enforces idempotency, optimistic locking, cross-tenant isolation, and immutable usage ledger' do
    first = service.create_insight(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      canonical_theme: 'bulk_delete',
      category: 'feature_request',
      raw_quote: 'Need bulk delete for archived reports',
      linked_arr_usd: 10_000,
      mention_count: 1,
      idempotency_key: 'idem-1'
    )
    replay = service.create_insight(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      canonical_theme: 'bulk_delete',
      category: 'feature_request',
      raw_quote: 'Need bulk delete for archived reports',
      linked_arr_usd: 10_000,
      mention_count: 1,
      idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_insight(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_insight(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 9,
        mention_count: 5
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_insight(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: first[:record][:version],
      mention_count: 4
    )
    expect(updated[:record][:payload]['arr_priority_score']).to eq(40.0)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_insight(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
