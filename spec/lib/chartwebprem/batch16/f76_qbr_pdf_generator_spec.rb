# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch16/f76_qbr_pdf_generator'

RSpec.describe Chartwebprem::Batch16::F76QbrPdfGenerator do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f76_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'generates account-scoped QBR PDF metadata with deterministic SHA-256 digest and CloudEvents 1.0 envelope' do
    expected_sha = Digest::SHA256.hexdigest('acct-1:Acme Corp:2026-Q4:99.5:4.8')

    created = service.create_report(
      tenant_id: 'acct-1',
      actor_id: 'csm-1',
      account_name: 'Acme Corp',
      quarter: '2026-Q4',
      sla_attainment_pct: 99.5,
      csat_score: 4.8
    )

    payload = created[:record][:payload]
    expect(created[:feature_id]).to eq('R21-F76')
    expect(created[:entity_key]).to eq('chartwebprem_qbr_reports_f76')
    expect(payload['contract_version']).to eq('internal.core.v1')
    expect(payload['account_name']).to eq('Acme Corp')
    expect(payload['quarter']).to eq('2026-Q4')
    expect(payload['sla_attainment_pct']).to eq(99.5)
    expect(payload['csat_score']).to eq(4.8)
    expect(payload['pdf_sha256']).to eq(expected_sha)
    expect(payload['account_scoped']).to be(true)
    expect(payload['render_mode']).to eq('r01_branded_qbr_pdf')
    expect(payload['degraded_mode']).to be(false)
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects blank account_name, invalid quarter, out-of-range SLA, and out-of-range CSAT' do
    expect do
      service.create_report(
        tenant_id: 'acct-1', actor_id: 'csm-1', account_name: '   ',
        quarter: '2026-Q4', sla_attainment_pct: 99.0, csat_score: 4.5
      )
    end.to raise_error(ArgumentError, /account_name/)

    ['2026-Q5', '26-Q1', '1999-Q2', 'Q4-2026', ''].each do |invalid_quarter|
      expect do
        service.create_report(
          tenant_id: 'acct-1', actor_id: 'csm-1', account_name: 'Acme Corp',
          quarter: invalid_quarter, sla_attainment_pct: 99.0, csat_score: 4.5
        )
      end.to raise_error(ArgumentError, /quarter/)
    end

    [-0.1, 100.1, '99.0'].each do |invalid_sla|
      expect do
        service.create_report(
          tenant_id: 'acct-1', actor_id: 'csm-1', account_name: 'Acme Corp',
          quarter: '2026-Q4', sla_attainment_pct: invalid_sla, csat_score: 4.5
        )
      end.to raise_error(ArgumentError, /sla_attainment_pct/)
    end

    [-0.1, 5.1, '4.5'].each do |invalid_csat|
      expect do
        service.create_report(
          tenant_id: 'acct-1', actor_id: 'csm-1', account_name: 'Acme Corp',
          quarter: '2026-Q4', sla_attainment_pct: 99.0, csat_score: invalid_csat
        )
      end.to raise_error(ArgumentError, /csat_score/)
    end
  end

  it 'enforces degraded-mode CSV fallback, idempotency, locking, tenant isolation, and immutable usage ledger' do
    degraded_registry.set('acct-deg', true)
    degraded = service.create_report(
      tenant_id: 'acct-deg', actor_id: 'csm-1', account_name: 'Fallback Inc',
      quarter: '2026-Q3', sla_attainment_pct: 97.2, csat_score: 4.2
    )
    expect(degraded[:record][:payload]['render_mode']).to eq('csv_metrics_fallback')
    expect(degraded[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_report(
      tenant_id: 'acct-1', actor_id: 'csm-1', account_name: 'Acme Corp',
      quarter: '2026-Q4', sla_attainment_pct: 98.4, csat_score: 4.6,
      idempotency_key: 'idem-f76-1'
    )
    replay = service.create_report(
      tenant_id: 'acct-1', actor_id: 'csm-1', account_name: 'Acme Corp',
      quarter: '2026-Q4', sla_attainment_pct: 98.4, csat_score: 4.6,
      idempotency_key: 'idem-f76-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_report(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_report(
        tenant_id: 'acct-1', actor_id: 'csm-1', id: first[:record][:id],
        expected_version: 9, sla_attainment_pct: 99.1
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_report(
      tenant_id: 'acct-1', actor_id: 'csm-1', id: first[:record][:id],
      expected_version: first[:record][:version],
      sla_attainment_pct: 99.1,
      csat_score: 4.9
    )
    expected_sha = Digest::SHA256.hexdigest('acct-1:Acme Corp:2026-Q4:99.1:4.9')
    expect(updated[:record][:payload]['pdf_sha256']).to eq(expected_sha)
    expect(service.list_reports(tenant_id: 'acct-1').length).to eq(1)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_report(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_report(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
