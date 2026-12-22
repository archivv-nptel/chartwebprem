# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch12/f58_outage_banner_deflection'

RSpec.describe Chartwebprem::Batch12::F58OutageBannerDeflection do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f58_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'keeps unconfirmed outages in draft and publishes live after admin confirmation' do
    draft = service.create_banner(
      tenant_id: 'acct-1', actor_id: 'agent-1', incident_key: 'inc-101', org_scope: 'eu-west',
      severity: 'major', banner_message: 'Elevated API latency detected.'
    )
    expect(draft[:record][:payload]['status']).to eq('draft_awaiting_admin_confirm')
    expect(draft[:record][:payload]['admin_confirmed']).to be(false)
    expect(draft[:record][:payload]['broadcast_mode']).to eq('realtime_widget_push')
    expect(draft[:record][:payload]['deflected_ticket_count']).to eq(0)
    expect(draft[:event]['specversion']).to eq('1.0')
    expect(draft[:event]['type']).to eq(described_class::EVENT_TYPE)

    published = service.update_banner(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: draft[:record][:id],
      expected_version: draft[:record][:version], admin_confirmed: true, deflected_ticket_count: 14
    )
    expect(published[:record][:payload]['status']).to eq('published_live')
    expect(published[:record][:payload]['admin_confirmed']).to be(true)
    expect(published[:record][:payload]['deflected_ticket_count']).to eq(14)
  end

  it 'validates severity, applies degraded static banner mode, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_banner(
        tenant_id: 'acct-1', actor_id: 'admin-1', incident_key: 'inc-bad', org_scope: 'global',
        severity: 'catastrophic', banner_message: 'Invalid severity test'
      )
    end.to raise_error(ArgumentError, /Unsupported severity/)

    expect do
      service.create_banner(
        tenant_id: 'acct-1', actor_id: 'admin-1', incident_key: 'inc-neg', org_scope: 'global',
        severity: 'minor', banner_message: 'Negative count test', deflected_ticket_count: -1
      )
    end.to raise_error(ArgumentError, /deflected_ticket_count/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_banner(
      tenant_id: 'acct-deg', actor_id: 'admin-1', incident_key: 'inc-deg', org_scope: 'global',
      severity: 'critical', banner_message: 'Service degradation.', admin_confirmed: true
    )
    expect(deg[:record][:payload]['broadcast_mode']).to eq('static_status_banner')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)
    expect(deg[:record][:payload]['status']).to eq('published_live')

    first = service.create_banner(
      tenant_id: 'acct-1', actor_id: 'admin-1', incident_key: 'inc-idem', org_scope: 'us-east',
      severity: 'minor', banner_message: 'Minor issue.', idempotency_key: 'idem-f58-1'
    )
    replay = service.create_banner(
      tenant_id: 'acct-1', actor_id: 'admin-1', incident_key: 'inc-idem', org_scope: 'us-east',
      severity: 'minor', banner_message: 'Minor issue.', idempotency_key: 'idem-f58-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_banner(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_banner(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 9, severity: 'major'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_banner(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
