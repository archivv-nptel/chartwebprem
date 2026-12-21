# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch15/f74_one_click_migrator'

RSpec.describe Chartwebprem::Batch15::F74OneClickMigrator do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f74_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates encrypted checkpoint-resumable migration jobs for zendesk, intercom, and freshdesk' do
    %w[zendesk intercom freshdesk].each_with_index do |source, idx|
      result = service.create_job(
        tenant_id: 'acct-1', actor_id: 'admin-1', source_platform: source,
        checkpoint_cursor: "cursor_#{idx}", tickets_imported: idx * 10, kb_articles_imported: idx * 2
      )
      payload = result[:record][:payload]

      expect(payload['contract_version']).to eq('internal.core.v1')
      expect(payload['source_platform']).to eq(source)
      expect(payload['checkpoint_cursor']).to eq("cursor_#{idx}")
      expect(payload['tickets_imported']).to eq(idx * 10)
      expect(payload['kb_articles_imported']).to eq(idx * 2)
      expect(payload['transient_encrypted']).to be(true)
      expect(payload['checkpoint_resumable']).to be(true)
      expect(payload['etl_state']).to eq('parallel_etl_running')
      expect(payload['degraded_mode']).to be(false)
      expect(result[:event]['specversion']).to eq('1.0')
      expect(result[:event]['type']).to eq(described_class::EVENT_TYPE)
    end
  end

  it 'rejects unsupported source platforms and invalid checkpoint or counter values' do
    expect do
      service.create_job(tenant_id: 'acct-1', actor_id: 'admin-1', source_platform: 'salesforce')
    end.to raise_error(ArgumentError, /Unsupported source_platform/)

    expect do
      service.create_job(tenant_id: 'acct-1', actor_id: 'admin-1', source_platform: 'zendesk', checkpoint_cursor: '   ')
    end.to raise_error(ArgumentError, /checkpoint_cursor/)

    [-1, '10', 1.5].each do |invalid_count|
      expect do
        service.create_job(tenant_id: 'acct-1', actor_id: 'admin-1', source_platform: 'intercom', tickets_imported: invalid_count)
      end.to raise_error(ArgumentError, /tickets_imported/)

      expect do
        service.create_job(tenant_id: 'acct-1', actor_id: 'admin-1', source_platform: 'freshdesk', kb_articles_imported: invalid_count)
      end.to raise_error(ArgumentError, /kb_articles_imported/)
    end
  end

  it 'pauses at checkpoint in degraded mode and enforces idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_job(tenant_id: 'acct-deg', actor_id: 'admin-1', source_platform: 'zendesk')
    expect(deg[:record][:payload]['etl_state']).to eq('checkpoint_paused')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_job(
      tenant_id: 'acct-1', actor_id: 'admin-1', source_platform: 'intercom',
      checkpoint_cursor: 'cursor_100', tickets_imported: 50, kb_articles_imported: 12,
      idempotency_key: 'idem-f74-1'
    )
    replay = service.create_job(
      tenant_id: 'acct-1', actor_id: 'admin-1', source_platform: 'intercom',
      checkpoint_cursor: 'cursor_100', tickets_imported: 50, kb_articles_imported: 12,
      idempotency_key: 'idem-f74-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_job(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_job(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id],
        expected_version: 9, checkpoint_cursor: 'cursor_200'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_job(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id],
      expected_version: first[:record][:version], checkpoint_cursor: 'cursor_200',
      tickets_imported: 120, kb_articles_imported: 25
    )
    expect(updated[:record][:payload]['checkpoint_cursor']).to eq('cursor_200')
    expect(updated[:record][:payload]['tickets_imported']).to eq(120)
    expect(updated[:record][:payload]['kb_articles_imported']).to eq(25)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_job(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_job(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
