# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch6/f30_neural_ocr'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch6::F30NeuralOcr do
  let(:tmpdir) { Dir.mktmpdir('f30_neural_ocr_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f30.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:sample_rows) do
    [
      %w[Item Qty Price],
      ['Widget A', '2', '10.00'],
      ['Widget B', '1', '25.50']
    ]
  end

  let(:sample_boxes) do
    [
      { 'text' => 'Invoice', 'bbox' => [0.05, 0.05, 0.25, 0.12] },
      { 'text' => 'Total', 'bbox' => [0.60, 0.80, 0.85, 0.88] }
    ]
  end

  after do
    FileUtils.rm_rf(tmpdir)
  end

  describe '#select_engine' do
    it 'routes confidence >= 0.90 to tesseract_fast' do
      expect(service.select_engine(confidence: 0.95)).to eq('tesseract_fast')
    end

    it 'routes confidence between 0.70 and 0.89 to surya_layout' do
      expect(service.select_engine(confidence: 0.78)).to eq('surya_layout')
    end

    it 'routes confidence < 0.70 to minicpm_v_vision' do
      expect(service.select_engine(confidence: 0.55)).to eq('minicpm_v_vision')
    end

    it 'forces tesseract_fast when degraded mode is active' do
      expect(service.select_engine(confidence: 0.55, degraded: true)).to eq('tesseract_fast')
    end

    it 'raises ArgumentError when confidence exceeds 1.0' do
      expect { service.select_engine(confidence: 1.05) }.to raise_error(ArgumentError)
    end
  end

  describe '#rows_to_markdown' do
    it 'serializes rows deterministically into a Markdown table' do
      expected = [
        '| Item | Qty | Price |',
        '| --- | --- | --- |',
        '| Widget A | 2 | 10.00 |',
        '| Widget B | 1 | 25.50 |'
      ].join("\n")

      expect(service.rows_to_markdown(sample_rows)).to eq(expected)
    end
  end

  describe 'CRUD, idempotency, isolation, and usage ledger' do
    it 'creates a job with Markdown table, SHA-256 digest, and CloudEvents 1.0 envelope' do
      res = service.create_job(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        attachment_name: 'invoice_001.pdf',
        confidence: 0.78,
        rows: sample_rows,
        boxes: sample_boxes
      )

      expect(res[:feature_id]).to eq('R21-F30')
      expect(res[:entity_key]).to eq('chartwebprem_ocr_extraction_jobs_f30')
      expect(res[:contract_version]).to eq('contracts.pdf.ops.http.v1')
      expect(res[:record][:payload]['engine']).to eq('surya_layout')
      expect(res[:record][:payload]['markdown_table']).to include('| Widget A | 2 | 10.00 |')
      expect(res[:record][:payload]['extraction_sha256']).to match(/\A[0-9a-f]{64}\z/)
      expect(res[:event]['specversion']).to eq('1.0')
      expect(res[:event]['type']).to eq('com.meridian.r21.r34_neural_ocr_r43_attachment_ingestion.v1')
    end

    it 'forces tesseract_fast for a tenant registered as degraded' do
      degraded_registry.set('tenant-degraded', true)

      res = service.create_job(
        tenant_id: 'tenant-degraded',
        actor_id: 'user-1',
        attachment_name: 'scan.pdf',
        confidence: 0.45,
        rows: sample_rows,
        boxes: sample_boxes
      )

      expect(res[:record][:payload]['engine']).to eq('tesseract_fast')
      expect(res[:record][:payload]['degraded_mode']).to be(true)
    end

    it 'rejects invalid confidence > 1.0 with ArgumentError' do
      expect do
        service.create_job(
          tenant_id: 'tenant-alpha',
          actor_id: 'user-1',
          attachment_name: 'bad.pdf',
          confidence: 1.25
        )
      end.to raise_error(ArgumentError)
    end

    it 'rejects out-of-range bounding box coordinates with ArgumentError' do
      bad_boxes = [{ 'text' => 'Overflow', 'bbox' => [0.1, 0.2, 1.5, 0.8] }]

      expect do
        service.create_job(
          tenant_id: 'tenant-alpha',
          actor_id: 'user-1',
          attachment_name: 'bad_bbox.pdf',
          confidence: 0.85,
          boxes: bad_boxes
        )
      end.to raise_error(ArgumentError)
    end

    it 'replays the same record on Idempotency-Key match' do
      first = service.create_job(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        attachment_name: 'dup.pdf',
        confidence: 0.92,
        rows: sample_rows,
        idempotency_key: 'idem-f30-001'
      )
      second = service.create_job(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        attachment_name: 'dup.pdf',
        confidence: 0.92,
        rows: sample_rows,
        idempotency_key: 'idem-f30-001'
      )

      expect(second[:record][:id]).to eq(first[:record][:id])
    end

    it 'enforces optimistic locking with ConflictError on stale expected_version' do
      created = service.create_job(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        attachment_name: 'ver.pdf',
        confidence: 0.55,
        rows: sample_rows
      )
      job_id = created[:record][:id]

      updated = service.update_job(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        id: job_id,
        expected_version: 1,
        confidence: 0.91
      )
      expect(updated[:record][:version]).to eq(2)
      expect(updated[:record][:payload]['engine']).to eq('tesseract_fast')

      expect do
        service.update_job(
          tenant_id: 'tenant-alpha',
          actor_id: 'user-1',
          id: job_id,
          expected_version: 1,
          confidence: 0.95
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces cross-tenant isolation with NotFoundError' do
      created = service.create_job(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        attachment_name: 'secret.pdf',
        confidence: 0.88
      )

      expect do
        service.get_job(tenant_id: 'tenant-beta', id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'deletes a job without refunding the usage ledger' do
      created = service.create_job(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        attachment_name: 'billable.pdf',
        confidence: 0.80,
        rows: sample_rows
      )
      expect(service.total_usage(tenant_id: 'tenant-alpha')).to eq(1)

      deleted = service.delete_job(tenant_id: 'tenant-alpha', id: created[:record][:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: 'tenant-alpha')).to eq(1)
    end
  end
end
