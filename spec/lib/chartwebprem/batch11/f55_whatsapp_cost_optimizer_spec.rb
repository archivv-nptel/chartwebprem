# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch11/f55_whatsapp_cost_optimizer'

RSpec.describe Chartwebprem::Batch11::F55WhatsappCostOptimizer do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f55_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'prices 24h free service window at $0.00 and outside window at zero-markup Meta base rate' do
    free_send = service.create_dispatch(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      phone_e164: '+14155550100',
      category: 'utility',
      template_body: 'Hi {{1}}, your order is ready.',
      hours_since_customer_msg: 12.5,
      customer_opted_in: true
    )
    expect(free_send[:record][:payload]['window_status']).to eq('free_service_window')
    expect(free_send[:record][:payload]['estimated_cost_usd']).to eq(0.0)
    expect(free_send[:record][:payload]['markup_pct']).to eq(0.0)
    expect(free_send[:record][:payload]['dispatch_status']).to eq('dispatched')
    expect(free_send[:event]['specversion']).to eq('1.0')
    expect(free_send[:event]['type']).to eq(described_class::EVENT_TYPE)
    expect(free_send[:event]['tenantid']).to eq('acct-1')

    paid_send = service.create_dispatch(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      phone_e164: '+14155550101',
      category: 'marketing',
      template_body: 'Hello {{1}}, check out {{2}}.',
      hours_since_customer_msg: 30.0,
      customer_opted_in: true
    )
    expect(paid_send[:record][:payload]['window_status']).to eq('paid_template')
    expect(paid_send[:record][:payload]['estimated_cost_usd']).to eq(0.06)
    expect(paid_send[:record][:payload]['markup_pct']).to eq(0.0)
    expect(paid_send[:record][:payload]['dispatch_status']).to eq('dispatched')
  end

  it 'rejects missing opt-in and malformed template placeholders' do
    expect do
      service.create_dispatch(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        phone_e164: '+14155550102',
        category: 'utility',
        template_body: 'Hello {{1}}',
        hours_since_customer_msg: 4.0,
        customer_opted_in: false
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, 'Customer WhatsApp opt-in required')

    expect do
      service.create_dispatch(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        phone_e164: '+14155550102',
        category: 'authentication',
        template_body: 'Your code is {{1}.',
        hours_since_customer_msg: 4.0,
        customer_opted_in: true
      )
    end.to raise_error(ArgumentError, 'Template has malformed placeholders')
  end

  it 'defers paid templates in degraded mode while allowing free window sends' do
    degraded_registry.set('acct-deg', true)

    deferred = service.create_dispatch(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      phone_e164: '+14155550103',
      category: 'utility',
      template_body: 'Reminder for {{1}}',
      hours_since_customer_msg: 48.0,
      customer_opted_in: true
    )
    expect(deferred[:record][:payload]['dispatch_status']).to eq('deferred_until_free_window')
    expect(deferred[:record][:payload]['degraded_mode']).to be(true)

    allowed = service.create_dispatch(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      phone_e164: '+14155550103',
      category: 'utility',
      template_body: 'Follow-up for {{1}}',
      hours_since_customer_msg: 6.0,
      customer_opted_in: true
    )
    expect(allowed[:record][:payload]['window_status']).to eq('free_service_window')
    expect(allowed[:record][:payload]['dispatch_status']).to eq('dispatched')
    expect(allowed[:record][:payload]['degraded_mode']).to be(true)
  end

  it 'enforces idempotency replay, optimistic locking, cross-tenant isolation, and immutable usage' do
    first = service.create_dispatch(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      phone_e164: '+14155550104',
      category: 'authentication',
      template_body: 'OTP: {{1}}',
      hours_since_customer_msg: 2.0,
      customer_opted_in: true,
      idempotency_key: 'idem-f55-1'
    )
    replay = service.create_dispatch(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      phone_e164: '+14155550104',
      category: 'authentication',
      template_body: 'OTP: {{1}}',
      hours_since_customer_msg: 2.0,
      customer_opted_in: true,
      idempotency_key: 'idem-f55-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_dispatch(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_dispatch(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 9,
        hours_since_customer_msg: 30.0
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_dispatch(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: 1,
      hours_since_customer_msg: 30.0
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['window_status']).to eq('paid_template')
    expect(updated[:record][:payload]['estimated_cost_usd']).to eq(0.02)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_dispatch(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
