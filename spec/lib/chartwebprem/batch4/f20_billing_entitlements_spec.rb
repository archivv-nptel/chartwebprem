require 'rails_helper'

RSpec.describe Chartwebprem::Batch4::F20BillingEntitlements do
  let!(:account) { create(:account, custom_attributes: { 'stripe_customer_id' => 'cus_Solar' }) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:secret) { SecureRandom.hex(32) }
  let(:inbox) { Chartwebprem::BillingInbox.new }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: described_class::FEATURE_ID, signing_secret: secret)
  end
  let(:service) { described_class.new(repo: repo, account: account, user: admin) }
  let(:start) { 2.days.ago.to_i }
  let(:finish) { 2.days.from_now.to_i }
  let(:errors) { Chartwebprem::RuntimePrimitives }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => secret, 'CHARTWEBPREM_STRIPE_PRO_PRICE' => 'price_A',
                      'CHARTWEBPREM_STRIPE_ENTERPRISE_PRICE' => 'price_B') { example.run }
  end

  def record(kind, id, details, **options)
    inbox.accept(tenant_id: account.id, customer: 'cus_Solar', kind: kind, provider_event: id, resource: options.fetch(:resource, 'sub_T'),
                 occurred_at: Time.at(options.fetch(:at, Time.current.to_i)).utc, units: options.fetch(:units, 0), details: details.stringify_keys)
  end

  def subscribe(status = 'active', at: Time.current.to_i, price: 'price_A')
    data = { status: status, started: start, from: start, until: finish, price: price }
    record('subscription', SecureRandom.uuid, data, at: at)
  end

  it 'uses UTC half-open windows and counts only accepted usage, including the exact lower boundary' do
    subscribe
    record('usage', 'historical', {}, at: start - 1, units: 7, resource: 'accepted_operation')
    record('usage', 'boundary', {}, at: start, units: 50_001, resource: 'resolved_conversation')
    record('usage', 'next', {}, at: finish, units: 13, resource: 'accepted_operation')
    expect(service.overview).to include(units: 50_001, overage_units: 1, usage: { 'resolved_conversation' => 50_001 })
    expect(service.overview[:plan]).to include('tier' => 'pro', 'quota' => 50_000)
  end

  it 'expires the subscription, evicts stale grants on cancellation and rejects unmapped prices' do
    subscribe('active', at: 20.minutes.ago.to_i, price: 'price_Unknown')
    expect(service.overview.dig(:plan, 'tier')).to eq('free')
    subscribe('trialing', at: 10.minutes.ago.to_i, price: 'price_B')
    expect(service.overview.dig(:plan, 'tier')).to eq('enterprise')
    travel_to Time.at(finish).utc do
      expect(service.overview.dig(:plan, 'tier')).to eq('free')
    end
    subscribe('canceled')
    expect(service.overview.dig(:plan, 'tier')).to eq('free')
    subscribe('active', at: 5.minutes.ago.to_i)
    expect(service.overview.dig(:plan, 'status')).to eq('canceled')
  end

  it 'reconciles issued credits once, including credit-before-invoice delivery and voids' do
    note = { invoice: 'in_A', amount: 100, currency: 'usd', status: 'issued' }
    record('credit', 'first', note, resource: 'cn_A', at: 1.minute.ago.to_i)
    expect(service.overview[:invoices]).to be_empty
    invoice = { status: 'paid', currency: 'usd', total: 400, paid: 400 }
    record('invoice', 'bill', invoice, resource: 'in_A')
    record('invoice', 'bill2', invoice, resource: 'in_A')
    expect(service.overview[:invoices].sole).to include('adjusted_total' => 300, 'credits' => 100)
    record('credit', 'void', note.merge(status: 'void'), resource: 'cn_A')
    expect(service.overview[:invoices].sole).to include('adjusted_total' => 400, 'credits' => 0)
    expect(service.overview[:units]).to eq(0)
  end

  it 'rejects corrupted invoices and rolls back incomplete receipt inserts' do
    invoice = { status: 'paid', currency: 'usd', total: 400, paid: 400 }
    Chartwebprem::BillingReceipt.transaction(requires_new: true) do
      record('invoice', 'retry', invoice, resource: 'in_A')
      raise ActiveRecord::Rollback
    end
    expect(record('invoice', 'retry', invoice, resource: 'in_A')[:replayed]).to be(false)
    sql = "UPDATE chartwebprem_billing_receipts SET signature='changed' WHERE tenant_id=$1"
    Chartwebprem::BillingReceipt.connection.raw_connection.exec_params(sql, [account.id])
    expect { service.overview }.to raise_error(errors::ConflictError)
  end

  it 'rejects credits in the wrong currency without merging amounts' do
    record('invoice', 'bill', { status: 'paid', currency: 'usd', total: 300, paid: 300 }, resource: 'in_A')
    record('credit', 'credit', { status: 'issued', amount: 11, currency: 'eur', invoice: 'in_A' }, resource: 'cn_A')
    expect { service.overview }.to raise_error(errors::ConflictError)
  end

  it 'fails closed when a paid and delinquent update have the same second, then accepts an explicit recovery' do
    now = Time.current.to_i
    subscribe('past_due', at: now)
    subscribe('active', at: now)
    expect(service.overview.dig(:plan, 'status')).to eq('past_due')
    subscribe('active', at: now + 1)
    expect(service.overview.dig(:plan, 'tier')).to eq('pro')
  end

  it 'rejects an altered Redis cache entry and recovers from durable receipts after eviction' do
    subscribe
    expect(service.overview.dig(:plan, 'tier')).to eq('pro')
    version = Chartwebprem::BillingReceipt.where(tenant_id: account.id).maximum(:id)
    key = service.send(:cache_key, version)
    original = Redis::Alfred.get(key)
    expect(original).to be_present
    Redis::Alfred.setex(key, original.sub('pro', 'enterprise'), 60)
    expect { service.overview }.to raise_error(errors::ConflictError)
    Redis::Alfred.delete(key)
    expect(service.overview.dig(:plan, 'tier')).to eq('pro')
  ensure
    Redis::Alfred.delete(key) if key
  end

  it 'refuses an adjustment above the invoiced amount' do
    record('invoice', 'bill', { status: 'paid', currency: 'usd', total: 300, paid: 300 }, resource: 'in_A')
    record('credit', 'credit', { status: 'issued', amount: 301, currency: 'usd', invoice: 'in_A' }, resource: 'cn_A')
    expect { service.overview }.to raise_error(errors::ConflictError)
  end
end
