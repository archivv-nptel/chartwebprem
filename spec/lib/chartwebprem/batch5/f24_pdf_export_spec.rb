# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch5/f24_pdf_export'

RSpec.describe Chartwebprem::Batch5::F24PdfExport do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f24_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'renders deterministic HTML with identical render_sha256 across runs and escapes XSS payloads' do
    sections = [{ heading: 'Summary', body: '<script>alert("xss")</script> Safe & Sound' }]
    first = service.render_deterministic_html(title: 'Q4 <Report>', brand_hex: '#1A2B3C', sections: sections)
    second = service.render_deterministic_html(title: 'Q4 <Report>', brand_hex: '#1a2b3c', sections: sections)

    expect(first[:html]).to eq(second[:html])
    expect(first[:render_sha256]).to eq(second[:render_sha256])
    expect(first[:render_sha256]).to match(/\A[0-9a-f]{64}\z/)
    expect(first[:html]).not_to include('<script>')
    expect(first[:html]).to include('&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt;')
    expect(first[:html]).to include('Q4 &lt;Report&gt;')
    expect(first[:html]).to include('--brand:#1a2b3c;')
  end

  it 'rejects invalid brand_hex and unsupported formats' do
    sections = [{ heading: 'Intro', body: 'Hello' }]

    expect do
      service.create_export_job(
        tenant_id: 'acct-1', actor_id: 'user-1', title: 'Bad Color', brand_hex: 'red', sections: sections
      )
    end.to raise_error(ArgumentError, /Invalid brand_hex/)

    expect do
      service.create_export_job(
        tenant_id: 'acct-1', actor_id: 'user-1', title: 'Bad Format',
        brand_hex: '#00ffaa', sections: sections, format: 'docx'
      )
    end.to raise_error(ArgumentError, /Unsupported format/)
  end

  it 'switches to html_fallback when the tenant is in degraded mode' do
    degraded_registry.set('acct-degraded', true)

    res = service.create_export_job(
      tenant_id: 'acct-degraded',
      actor_id: 'user-1',
      title: 'Fallback Report',
      brand_hex: '#123456',
      sections: [{ heading: 'KPI', body: 'Revenue up 12%' }],
      format: 'pdf_a4'
    )

    expect(res[:record][:payload]['degraded_mode']).to be(true)
    expect(res[:record][:payload]['requested_format']).to eq('pdf_a4')
    expect(res[:record][:payload]['effective_format']).to eq('html_fallback')
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'enforces Idempotency-Key replay, optimistic locking, tenant isolation, and immutable usage ledger' do
    sections = [{ heading: 'Overview', body: 'Deterministic content' }]
    first = service.create_export_job(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      title: 'Board Deck',
      brand_hex: '#336699',
      sections: sections,
      format: 'pdf_letter',
      idempotency_key: 'idem-f24-1'
    )
    replay = service.create_export_job(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      title: 'Board Deck',
      brand_hex: '#336699',
      sections: sections,
      format: 'pdf_letter',
      idempotency_key: 'idem-f24-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])
    expect(first[:record][:payload]['effective_format']).to eq('pdf_letter')

    expect do
      service.get_export_job(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_export_job(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      title: 'Board Deck v2'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['title']).to eq('Board Deck v2')

    expect do
      service.update_export_job(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        title: 'Stale Update'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    expect(usage_before).to be > 0
    service.delete_export_job(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
