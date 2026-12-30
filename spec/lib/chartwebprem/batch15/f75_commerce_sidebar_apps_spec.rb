# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch15/f75_commerce_sidebar_apps'

RSpec.describe Chartwebprem::Batch15::F75CommerceSidebarApps do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f75_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'executes refund within the R22 cap and emits a CloudEvents 1.0 envelope' do
    result = service.create_action(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      provider: 'stripe',
      action_type: 'refund',
      order_reference: 'ORD-10042',
      refund_amount_cents: 12_500,
      max_refund_cap_cents: 50_000
    )

    payload = result[:record][:payload]
    expect(result[:feature_id]).to eq('R21-F75')
    expect(result[:entity_key]).to eq('chartwebprem_commerce_actions_f75')
    expect(payload['provider']).to eq('stripe')
    expect(payload['action_type']).to eq('refund')
    expect(payload['order_reference']).to eq('ORD-10042')
    expect(payload['refund_amount_cents']).to eq(12_500)
    expect(payload['max_refund_cap_cents']).to eq(50_000)
    expect(payload['sidebar_mode']).to eq('live_commerce_proxy')
    expect(payload['degraded_mode']).to be(false)
    expect(result[:event]['specversion']).to eq('1.0')
    expect(result[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'blocks refunds exceeding max_refund_cap_cents with AuthorizationError' do
    expect do
      service.create_action(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        provider: 'shopify',
        action_type: 'refund',
        order_reference: 'ORD-OVERCAP',
        refund_amount_cents: 50_001,
        max_refund_cap_cents: 50_000
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, 'Refund exceeds R22 cap')
  end

  it 'rejects unsupported providers, invalid action types, empty orders, and negative amounts' do
    expect do
      service.create_action(
        tenant_id: 'acct-1', actor_id: 'agent-1', provider: 'paypal',
        action_type: 'inspect_order', order_reference: 'ORD-1'
      )
    end.to raise_error(ArgumentError, /provider/)

    expect do
      service.create_action(
        tenant_id: 'acct-1', actor_id: 'agent-1', provider: 'chargebee',
        action_type: 'delete_order', order_reference: 'ORD-1'
      )
    end.to raise_error(ArgumentError, /action_type/)

    expect do
      service.create_action(
        tenant_id: 'acct-1', actor_id: 'agent-1', provider: 'stripe',
        action_type: 'inspect_order', order_reference: '   '
      )
    end.to raise_error(ArgumentError, /order_reference/)

    expect do
      service.create_action(
        tenant_id: 'acct-1', actor_id: 'agent-1', provider: 'stripe',
        action_type: 'refund', order_reference: 'ORD-1', refund_amount_cents: -1
      )
    end.to raise_error(ArgumentError, /refund_amount_cents/)

    expect do
      service.create_action(
        tenant_id: 'acct-1', actor_id: 'agent-1', provider: 'stripe',
        action_type: 'refund', order_reference: 'ORD-1', max_refund_cap_cents: '5000'
      )
    end.to raise_error(ArgumentError, /max_refund_cap_cents/)
  end

  it 'switches to cached_order_snapshot in degraded mode and enforces idempotency, locking, isolation, and usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_action(
      tenant_id: 'acct-deg', actor_id: 'agent-1', provider: 'chargebee',
      action_type: 'cancel_subscription', order_reference: 'SUB-77'
    )
    expect(deg[:record][:payload]['sidebar_mode']).to eq('cached_order_snapshot')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_action(
      tenant_id: 'acct-1', actor_id: 'agent-1', provider: 'shopify',
      action_type: 'reship_order', order_reference: 'ORD-IDEM', idempotency_key: 'idem-f75-1'
    )
    replay = service.create_action(
      tenant_id: 'acct-1', actor_id: 'agent-1', provider: 'shopify',
      action_type: 'reship_order', order_reference: 'ORD-IDEM', idempotency_key: 'idem-f75-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    listed = service.list_actions(tenant_id: 'acct-1')
    expect(listed.map { |r| r[:id] }).to include(first[:record][:id])

    expect do
      service.get_action(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_action(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
        expected_version: 9, action_type: 'inspect_order'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_action(
      tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
      expected_version: first[:record][:version], action_type: 'refund', refund_amount_cents: 1_500
    )
    expect(updated[:record][:payload]['action_type']).to eq('refund')
    expect(updated[:record][:payload]['refund_amount_cents']).to eq(1_500)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    deleted = service.delete_action(tenant_id: 'acct-1', id: first[:record][:id])
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_action(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
