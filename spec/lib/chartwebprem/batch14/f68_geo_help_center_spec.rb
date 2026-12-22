# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch14/f68_geo_help_center'

RSpec.describe Chartwebprem::Batch14::F68GeoHelpCenter do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f68_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }
  let(:articles) do
    [
      { 'title' => 'Getting Started', 'url' => 'https://help.example.com/getting-started' },
      { 'title' => 'API Authentication', 'url' => 'https://help.example.com/api-auth' }
    ]
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'generates llms.txt with SHA-256 digest for public portals and blocks private visibility' do
    ok = service.create_export(
      tenant_id: 'acct-1', actor_id: 'agent-1', portal_slug: 'acme-docs',
      export_format: 'llms_txt', visibility: 'public', articles: articles,
      idempotency_key: 'idem-f68-1'
    )
    expected_rendered = "# acme-docs\n- [Getting Started](https://help.example.com/getting-started)\n- [API Authentication](https://help.example.com/api-auth)"
    expect(ok[:record][:payload]['rendered_llms_txt']).to eq(expected_rendered)
    expect(ok[:record][:payload]['content_sha256']).to eq(Chartwebprem::RuntimePrimitives.sha256_hex(expected_rendered))
    expect(ok[:record][:payload]['search_mode']).to eq('r24_hybrid_edge_search')
    expect(ok[:record][:payload]['degraded_mode']).to be(false)
    expect(ok[:event]['specversion']).to eq('1.0')
    expect(ok[:event]['type']).to eq(described_class::EVENT_TYPE)

    expect do
      service.create_export(
        tenant_id: 'acct-1', actor_id: 'agent-1', portal_slug: 'internal-docs',
        export_format: 'llms_txt', visibility: 'private', articles: articles
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, /Only public portals/)
  end

  it 'validates format, enforces degraded static cache, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_export(
        tenant_id: 'acct-1', actor_id: 'agent-1', portal_slug: 'acme-docs',
        export_format: 'pdf', visibility: 'public', articles: articles
      )
    end.to raise_error(ArgumentError, /export_format/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_export(
      tenant_id: 'acct-deg', actor_id: 'agent-1', portal_slug: 'acme-docs',
      export_format: 'markdown', visibility: 'public', articles: articles
    )
    expect(deg[:record][:payload]['search_mode']).to eq('static_llms_txt_cache')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_export(
      tenant_id: 'acct-1', actor_id: 'agent-1', portal_slug: 'acme-docs',
      export_format: 'llms_txt', visibility: 'public', articles: articles, idempotency_key: 'idem-1'
    )
    replay = service.create_export(
      tenant_id: 'acct-1', actor_id: 'agent-1', portal_slug: 'acme-docs',
      export_format: 'llms_txt', visibility: 'public', articles: articles, idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_export(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_export(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
        expected_version: 9, export_format: 'markdown'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_export(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
