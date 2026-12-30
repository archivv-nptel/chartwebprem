# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch10/f47_shared_channel_hub'

RSpec.describe Chartwebprem::Batch10::F47SharedChannelHub do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f47_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) do
    described_class.new(
      repo: repo,
      signing_secret_provider: -> { 'a' * 40 },
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'binds Slack Connect and MS Teams channels with valid HMAC-SHA256 attestation and rejects tampering' do
    slack = service.create_channel(
      tenant_id: 'acct-1', actor_id: 'admin-1', platform: 'slack_connect',
      channel_id: 'C0123456789', org_id: 'T0123456789', trigger_mode: 'emoji_reaction',
      allowed_roles: %w[administrator agent], idempotency_key: 'idem-f47-slack'
    )
    slack_payload = slack[:record][:payload]
    expect(slack_payload['sync_mode']).to eq('bidirectional_realtime')
    expect(slack_payload['degraded_mode']).to be(false)
    expect(slack_payload['webhook_attestation_signature']).to match(/\A[0-9a-f]{64}\z/)
    expect(service.verify_channel_signature(slack_payload, slack_payload['webhook_attestation_signature'])).to be(true)

    tampered = slack_payload.merge('channel_id' => 'C9999999999')
    expect(service.verify_channel_signature(tampered, slack_payload['webhook_attestation_signature'])).to be(false)
    expect(service.verify_channel_signature(slack_payload, '0' * 64)).to be(false)

    teams = service.create_channel(
      tenant_id: 'acct-1', actor_id: 'admin-1', platform: 'ms_teams',
      channel_id: '19:abc@thread.tacv2', org_id: 'tenant-ms-001', trigger_mode: 'ai_intent',
      allowed_roles: %w[administrator]
    )
    teams_payload = teams[:record][:payload]
    expect(teams_payload['platform']).to eq('ms_teams')
    expect(service.verify_channel_signature(teams_payload, teams_payload['webhook_attestation_signature'])).to be(true)
    expect(teams[:event]['specversion']).to eq('1.0')
    expect(teams[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects unsupported platforms, enforces degraded mode, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_channel(
        tenant_id: 'acct-1', actor_id: 'admin-1', platform: 'discord',
        channel_id: 'D123', org_id: 'O123'
      )
    end.to raise_error(ArgumentError, /Unsupported platform/)

    expect do
      service.create_channel(
        tenant_id: 'acct-1', actor_id: 'admin-1', platform: 'slack_connect',
        channel_id: '   ', org_id: 'O123'
      )
    end.to raise_error(ArgumentError, /channel_id is required/)

    expect do
      service.create_channel(
        tenant_id: 'acct-1', actor_id: 'admin-1', platform: 'slack_connect',
        channel_id: 'C123', org_id: 'O123', allowed_roles: []
      )
    end.to raise_error(ArgumentError, /allowed_roles/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_channel(
      tenant_id: 'acct-deg', actor_id: 'admin-1', platform: 'slack_connect',
      channel_id: 'CDEG001', org_id: 'TDEG001'
    )
    expect(deg[:record][:payload]['sync_mode']).to eq('queue_outbound_only')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_channel(
      tenant_id: 'acct-1', actor_id: 'admin-1', platform: 'slack_connect',
      channel_id: 'CIDEM01', org_id: 'TIDEM01', idempotency_key: 'idem-1'
    )
    replay = service.create_channel(
      tenant_id: 'acct-1', actor_id: 'admin-1', platform: 'slack_connect',
      channel_id: 'CIDEM01', org_id: 'TIDEM01', idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_channel(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_channel(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id],
      expected_version: 1, trigger_mode: 'all_threads', allowed_roles: %w[administrator]
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['trigger_mode']).to eq('all_threads')
    expect(
      service.verify_channel_signature(updated[:record][:payload], updated[:record][:payload]['webhook_attestation_signature'])
    ).to be(true)

    expect do
      service.update_channel(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id],
        expected_version: 1, trigger_mode: 'ai_intent'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_channel(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
