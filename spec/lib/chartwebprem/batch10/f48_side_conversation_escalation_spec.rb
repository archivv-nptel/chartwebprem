# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch10/f48_side_conversation_escalation'

RSpec.describe Chartwebprem::Batch10::F48SideConversationEscalation do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f48_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'strips customer email and phone PII from repro summary and emits CloudEvent 1.0' do
    res = service.create_escalation(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-100',
      tracker: 'jira',
      external_issue_key: 'ENG-421',
      repro_summary: 'Customer jane.doe@example.com called from 415-555-0199 reporting crash on export',
      idempotency_key: 'idem-f48-1'
    )

    payload = res[:record][:payload]
    expect(payload['pii_stripped']).to be(true)
    expect(payload['repro_summary']).to include('[REDACTED_EMAIL]')
    expect(payload['repro_summary']).to include('[REDACTED_PHONE]')
    expect(payload['repro_summary']).not_to include('jane.doe@example.com')
    expect(payload['repro_summary']).not_to include('415-555-0199')
    expect(payload['webhook_sync_mode']).to eq('bidirectional_webhook')
    expect(payload['degraded_mode']).to be(false)
    expect(payload['engineering_status']).to eq('open')
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects unsupported trackers, enforces degraded local_side_thread_only, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_escalation(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'tkt-101',
        tracker: 'bugzilla',
        external_issue_key: 'BUG-1',
        repro_summary: 'Repro steps'
      )
    end.to raise_error(ArgumentError, /Unsupported tracker/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_escalation(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      ticket_id: 'tkt-102',
      tracker: 'github',
      external_issue_key: 'org/repo#88',
      repro_summary: 'Timeout when syncing webhooks'
    )
    expect(deg[:record][:payload]['webhook_sync_mode']).to eq('local_side_thread_only')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_escalation(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-103',
      tracker: 'plane',
      external_issue_key: 'CORE-77',
      repro_summary: 'Initial repro for bob@acme.test',
      idempotency_key: 'idem-replay-1'
    )
    replay = service.create_escalation(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-103',
      tracker: 'plane',
      external_issue_key: 'CORE-77',
      repro_summary: 'Initial repro for bob@acme.test',
      idempotency_key: 'idem-replay-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_escalation(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_escalation(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      id: first[:record][:id],
      expected_version: 1,
      repro_summary: 'Updated repro contact 212 555 0144',
      engineering_status: 'in_progress'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['engineering_status']).to eq('in_progress')
    expect(updated[:record][:payload]['repro_summary']).to include('[REDACTED_PHONE]')
    expect(updated[:record][:payload]['repro_summary']).not_to include('212 555 0144')

    expect do
      service.update_escalation(
        tenant_id: 'acct-1',
        actor_id: 'admin-1',
        id: first[:record][:id],
        expected_version: 1,
        engineering_status: 'fixed'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    deleted = service.delete_escalation(tenant_id: 'acct-1', id: first[:record][:id])
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
