# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch12/f59_voice_warm_handoff'

RSpec.describe Chartwebprem::Batch12::F59VoiceWarmHandoff do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f59_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates a warm handoff with R10 consent chime, SHA-256 summary digest, and CloudEvents 1.0 envelope' do
    summary = 'Customer verified identity and requested billing escalation.'
    res = service.create_handoff(
      tenant_id: 'acct-1',
      actor_id: 'voice-bot-1',
      call_session_id: 'call-001',
      target_agent_id: 'agent-42',
      live_call_summary: summary,
      recording_consent_chime_played: true,
      transport: 'sip',
      idempotency_key: 'idem-f59-1'
    )

    payload = res[:record][:payload]
    expect(res[:feature_id]).to eq('R21-F59')
    expect(payload['summary_sha256']).to eq(Digest::SHA256.hexdigest(summary))
    expect(payload['effective_transport']).to eq('sip')
    expect(payload['degraded_mode']).to be(false)
    expect(payload['recording_consent_chime_played']).to be(true)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'blocks handoff without R10 recording consent chime and rejects invalid transport' do
    expect do
      service.create_handoff(
        tenant_id: 'acct-1',
        actor_id: 'voice-bot-1',
        call_session_id: 'call-002',
        target_agent_id: 'agent-42',
        live_call_summary: 'Summary text',
        recording_consent_chime_played: false
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, /R10 recording consent chime required before handoff/)

    expect do
      service.create_handoff(
        tenant_id: 'acct-1',
        actor_id: 'voice-bot-1',
        call_session_id: 'call-003',
        target_agent_id: 'agent-42',
        live_call_summary: 'Summary text',
        recording_consent_chime_played: true,
        transport: 'carrier_pigeon'
      )
    end.to raise_error(ArgumentError, /Unsupported transport/)
  end

  it 'switches to pstn_failover in degraded mode and enforces idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_handoff(
      tenant_id: 'acct-deg',
      actor_id: 'voice-bot-1',
      call_session_id: 'call-deg-1',
      target_agent_id: 'agent-99',
      live_call_summary: 'Degraded call summary',
      recording_consent_chime_played: true,
      transport: 'webrtc'
    )
    expect(deg[:record][:payload]['effective_transport']).to eq('pstn_failover')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_handoff(
      tenant_id: 'acct-1',
      actor_id: 'voice-bot-1',
      call_session_id: 'call-100',
      target_agent_id: 'agent-1',
      live_call_summary: 'Initial summary',
      recording_consent_chime_played: true,
      idempotency_key: 'idem-replay-1'
    )
    replay = service.create_handoff(
      tenant_id: 'acct-1',
      actor_id: 'voice-bot-1',
      call_session_id: 'call-100',
      target_agent_id: 'agent-1',
      live_call_summary: 'Initial summary',
      recording_consent_chime_played: true,
      idempotency_key: 'idem-replay-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_handoff(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_handoff(
        tenant_id: 'acct-1',
        actor_id: 'voice-bot-1',
        id: first[:record][:id],
        expected_version: 9,
        target_agent_id: 'agent-2'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_handoff(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
