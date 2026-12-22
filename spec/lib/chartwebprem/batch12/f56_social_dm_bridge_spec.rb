# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch12/f56_social_dm_bridge'

RSpec.describe Chartwebprem::Batch12::F56SocialDmBridge do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f56_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'escalates support social comments with preserved handle and thread lock while keeping promo non-escalated' do
    sup = service.create_escalation(
      tenant_id: 'acct-1', actor_id: 'agent-1', platform: 'x', social_handle: '@angry_buyer',
      post_excerpt: 'Checkout failed twice!', intent_class: 'support', idempotency_key: 'idem-f56-1'
    )
    expect(sup[:record][:payload]['social_handle']).to eq('@angry_buyer')
    expect(sup[:record][:payload]['escalated_to_support']).to be(true)

    promo = service.create_escalation(
      tenant_id: 'acct-1', actor_id: 'agent-1', platform: 'instagram', social_handle: '@fan_user',
      post_excerpt: 'Love the new launch!', intent_class: 'promo'
    )
    expect(promo[:record][:payload]['escalated_to_support']).to be(false)
  end

  it 'validates platform, enforces degraded ingest-only, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_escalation(
        tenant_id: 'acct-1', actor_id: 'agent-1', platform: 'myspace', social_handle: '@u', post_excerpt: 'help'
      )
    end.to raise_error(ArgumentError, /Unsupported platform/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_escalation(
      tenant_id: 'acct-deg', actor_id: 'agent-1', platform: 'tiktok', social_handle: '@u2', post_excerpt: 'bug'
    )
    expect(deg[:record][:payload]['sync_mode']).to eq('ingest_only_no_auto_reply')

    first = service.create_escalation(
      tenant_id: 'acct-1', actor_id: 'agent-1', platform: 'x', social_handle: '@u3', post_excerpt: 'broken', idempotency_key: 'idem-1'
    )
    replay = service.create_escalation(
      tenant_id: 'acct-1', actor_id: 'agent-1', platform: 'x', social_handle: '@u3', post_excerpt: 'broken', idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_escalation(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_escalation(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id], expected_version: 9, thread_lock_owner: 'r12_marketing'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_escalation(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
