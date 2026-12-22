# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch13/f61_cobrowse_session_replay'

RSpec.describe Chartwebprem::Batch13::F61CobrowseSessionReplay do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f61_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'attaches permissioned R07 session replay with enforced DOM input/card masking and blocks unpermissioned peeks' do
    ok = service.create_session(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-61',
      r07_replay_url: 'https://replay.r07.internal/s/991', customer_permission_granted: true,
      console_error_summary: 'TypeError: checkoutBtn is null', masked_selectors: ['.ssn-field'],
      idempotency_key: 'idem-f61-1'
    )
    expect(ok[:record][:payload]['pii_mask_enforced']).to be(true)
    expect(ok[:record][:payload]['masked_selectors']).to include('input[type=password]', '[data-card-number]', '.ssn-field')

    expect do
      service.create_session(
        tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-62',
        r07_replay_url: 'https://replay.r07.internal/s/992', customer_permission_granted: false
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, /permission required/)
  end

  it 'validates https URL, enforces degraded metadata-only, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_session(
        tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-63',
        r07_replay_url: 'http://insecure.local/s/1', customer_permission_granted: true
      )
    end.to raise_error(ArgumentError, /must be https/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_session(
      tenant_id: 'acct-deg', actor_id: 'agent-1', conversation_id: 'conv-64',
      r07_replay_url: 'https://replay.r07.internal/s/994', customer_permission_granted: true
    )
    expect(deg[:record][:payload]['stream_mode']).to eq('metadata_only_no_dom_stream')

    first = service.create_session(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-65',
      r07_replay_url: 'https://replay.r07.internal/s/995', customer_permission_granted: true, idempotency_key: 'idem-1'
    )
    replay = service.create_session(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-65',
      r07_replay_url: 'https://replay.r07.internal/s/995', customer_permission_granted: true, idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_session(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_session(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id], expected_version: 9, console_error_summary: 'Fixed'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_session(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
