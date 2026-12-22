# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch9/f42_replay_simulator'

RSpec.describe Chartwebprem::Batch9::F42ReplaySimulator do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f42_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:sample_batch) do
    [
      {
        ticket_id: 'T-101',
        transcript: 'Contact alice.smith@example.com about billing',
        baseline_resolved: true,
        candidate_resolved: true
      },
      {
        ticket_id: 'T-102',
        transcript: 'Escalate to ops@meridian.test immediately',
        baseline_resolved: false,
        candidate_resolved: true
      },
      {
        ticket_id: 'T-103',
        transcript: 'Follow up with bob+vip@corp.org',
        baseline_resolved: true,
        candidate_resolved: false
      }
    ]
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'computes net gain and regressions, scrubs email PII, and emits CloudEvents 1.0' do
    res = service.create_replay(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      samples: sample_batch,
      label: 'release-v2.1',
      idempotency_key: 'idem-f42-1'
    )

    payload = res[:record][:payload]
    expect(payload['total_tickets']).to eq(3)
    expect(payload['baseline_resolved_count']).to eq(2)
    expect(payload['candidate_resolved_count']).to eq(2)
    expect(payload['regressions_count']).to eq(1)
    expect(payload['net_gain']).to eq(0)
    expect(payload['safe_to_deploy']).to be(false)
    expect(payload['execution_mode']).to eq('full_replay')
    expect(payload['degraded_mode']).to be(false)

    transcripts = payload['samples'].map { |s| s['transcript'] }
    expect(transcripts).to all(include('[REDACTED_EMAIL]'))
    expect(transcripts.join(' ')).not_to match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/i)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'marks safe_to_deploy true when there are zero regressions and positive net gain' do
    samples = [
      { ticket_id: 'T-1', transcript: 'No email here', baseline_resolved: false, candidate_resolved: true },
      { ticket_id: 'T-2', transcript: 'Also clean', baseline_resolved: true, candidate_resolved: true }
    ]
    res = service.create_replay(tenant_id: 'acct-1', actor_id: 'admin-1', samples: samples)
    payload = res[:record][:payload]

    expect(payload['regressions_count']).to eq(0)
    expect(payload['net_gain']).to eq(1)
    expect(payload['safe_to_deploy']).to be(true)
  end

  it 'rejects empty samples with ArgumentError' do
    expect do
      service.create_replay(tenant_id: 'acct-1', actor_id: 'admin-1', samples: [])
    end.to raise_error(ArgumentError, /samples must not be empty/)
  end

  it 'switches to small_model_dry_run when tenant is in degraded mode' do
    degraded_registry.set('acct-deg', true)
    res = service.create_replay(
      tenant_id: 'acct-deg',
      actor_id: 'admin-1',
      samples: [{ ticket_id: 'T-9', transcript: 'user@example.com', baseline_resolved: true, candidate_resolved: true }]
    )
    payload = res[:record][:payload]

    expect(payload['execution_mode']).to eq('small_model_dry_run')
    expect(payload['degraded_mode']).to be(true)
  end

  it 'enforces idempotency, cross-tenant isolation, optimistic locking, and immutable usage ledger' do
    first = service.create_replay(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      samples: sample_batch,
      idempotency_key: 'idem-1'
    )
    replay = service.create_replay(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      samples: sample_batch,
      idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_replay(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_replay(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      id: first[:record][:id],
      expected_version: 1,
      samples: [{ ticket_id: 'T-201', transcript: 'fix@example.com', baseline_resolved: false, candidate_resolved: true }]
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['safe_to_deploy']).to be(true)
    expect(updated[:record][:payload]['samples'].first['transcript']).to eq('[REDACTED_EMAIL]')

    expect do
      service.update_replay(
        tenant_id: 'acct-1',
        actor_id: 'admin-1',
        id: first[:record][:id],
        expected_version: 1,
        label: 'stale-write'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_replay(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
