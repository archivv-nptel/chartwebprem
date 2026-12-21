# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch14/f69_multibrand_help_centers'

RSpec.describe Chartwebprem::Batch14::F69MultibrandHelpCenters do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f69_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'provisions custom domain portals with brand-isolated cookies, locales, and CloudEvents 1.0' do
    created = service.create_portal(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      brand_slug: 'acme-pro',
      custom_domain: 'Help.AcmePro.COM',
      locales: %w[en es fr],
      idempotency_key: 'idem-f69-1'
    )

    payload = created[:record][:payload]
    expect(payload['brand_slug']).to eq('acme-pro')
    expect(payload['custom_domain']).to eq('help.acmepro.com')
    expect(payload['brand_cookie_domain']).to eq('help.acmepro.com')
    expect(payload['cookie_isolated']).to be(true)
    expect(payload['locales']).to eq(%w[en es fr])
    expect(payload['ssl_status']).to eq('provisioned')
    expect(payload['routing_mode']).to eq('custom_cname_ssl')
    expect(payload['degraded_mode']).to be(false)

    event = created[:event]
    expect(event['specversion']).to eq('1.0')
    expect(event['type']).to eq(described_class::EVENT_TYPE)
    expect(event['tenantid']).to eq('acct-1')
  end

  it 'rejects invalid custom domain, blank brand_slug, and empty locales' do
    expect do
      service.create_portal(
        tenant_id: 'acct-1', actor_id: 'admin-1', brand_slug: 'acme',
        custom_domain: 'not_a_valid_domain', locales: %w[en]
      )
    end.to raise_error(ArgumentError, /custom_domain is invalid/)

    expect do
      service.create_portal(
        tenant_id: 'acct-1', actor_id: 'admin-1', brand_slug: '   ',
        custom_domain: 'help.acme.com', locales: %w[en]
      )
    end.to raise_error(ArgumentError, /brand_slug is required/)

    expect do
      service.create_portal(
        tenant_id: 'acct-1', actor_id: 'admin-1', brand_slug: 'acme',
        custom_domain: 'help.acme.com', locales: []
      )
    end.to raise_error(ArgumentError, /locales/)
  end

  it 'enforces degraded fallback, idempotency, optimistic locking, tenant isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_portal(
      tenant_id: 'acct-deg',
      actor_id: 'admin-1',
      brand_slug: 'deg-brand',
      custom_domain: 'support.degbrand.io',
      locales: %w[en de]
    )
    expect(deg[:record][:payload]['routing_mode']).to eq('primary_brand_fallback')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_portal(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      brand_slug: 'brand-a',
      custom_domain: 'help.branda.com',
      locales: %w[en],
      idempotency_key: 'idem-portal-1'
    )
    replay = service.create_portal(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      brand_slug: 'brand-a',
      custom_domain: 'help.branda.com',
      locales: %w[en],
      idempotency_key: 'idem-portal-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_portal(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_portal(
        tenant_id: 'acct-1',
        actor_id: 'admin-1',
        id: first[:record][:id],
        expected_version: 9,
        locales: %w[en es]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_portal(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      id: first[:record][:id],
      expected_version: first[:record][:version],
      locales: %w[en es]
    )
    expect(updated[:record][:payload]['locales']).to eq(%w[en es])
    expect(service.list_portals(tenant_id: 'acct-1').map { |r| r[:id] }).to include(first[:record][:id])

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_portal(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
