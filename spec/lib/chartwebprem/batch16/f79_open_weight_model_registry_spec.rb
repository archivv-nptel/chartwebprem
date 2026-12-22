# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch16/f79_open_weight_model_registry'

RSpec.describe Chartwebprem::Batch16::F79OpenWeightModelRegistry do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f79_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'registers Apache-2.0 and MIT commercial-safe models with CloudEvents 1.0 envelope' do
    apache = service.create_model(
      tenant_id: 'acct-1',
      actor_id: 'ml-admin',
      model_id: 'Qwen/Qwen3-4B-Instruct',
      weight_license: 'Apache-2.0',
      model_role: 'triage_slm',
      vram_gb: 12
    )

    payload = apache[:record][:payload]
    expected_sha = Digest::SHA256.hexdigest('acct-1:Qwen/Qwen3-4B-Instruct:Apache-2.0:triage_slm:12')
    expect(apache[:feature_id]).to eq('R21-F79')
    expect(apache[:entity_key]).to eq('chartwebprem_model_registry_f79')
    expect(payload['contract_version']).to eq('internal.core.v1')
    expect(payload['model_id']).to eq('Qwen/Qwen3-4B-Instruct')
    expect(payload['weight_license']).to eq('Apache-2.0')
    expect(payload['model_role']).to eq('triage_slm')
    expect(payload['vram_gb']).to eq(12)
    expect(payload['commercial_safe']).to be(true)
    expect(payload['serving_mode']).to eq('vllm_fp8_gpu_cluster')
    expect(payload['degraded_mode']).to be(false)
    expect(payload['license_audit_sha256']).to eq(expected_sha)
    expect(apache[:event]['specversion']).to eq('1.0')
    expect(apache[:event]['type']).to eq(described_class::EVENT_TYPE)

    mit = service.create_model(
      tenant_id: 'acct-1',
      actor_id: 'ml-admin',
      model_id: 'org/reranker-mit-v1',
      weight_license: 'MIT',
      model_role: 'embedding_reranker',
      vram_gb: 8
    )
    expect(mit[:record][:payload]['weight_license']).to eq('MIT')
    expect(mit[:record][:payload]['commercial_safe']).to be(true)
  end

  it 'blocks non-commercial or unapproved weight licenses with AuthorizationError' do
    ['CC-BY-NC-4.0', 'Llama-3.1-Community', 'GPL-3.0', ''].each do |bad_license|
      expect do
        service.create_model(
          tenant_id: 'acct-1',
          actor_id: 'ml-admin',
          model_id: 'restricted/model-x',
          weight_license: bad_license,
          model_role: 'resolution_moe',
          vram_gb: 48
        )
      end.to raise_error(
        Chartwebprem::RuntimePrimitives::AuthorizationError,
        'Non-commercial or unapproved weight license blocked'
      )
    end
  end

  it 'rejects blank model_id, invalid model_role, and invalid vram_gb' do
    expect do
      service.create_model(
        tenant_id: 'acct-1', actor_id: 'ml-admin', model_id: '   ',
        weight_license: 'Apache-2.0', model_role: 'triage_slm', vram_gb: 16
      )
    end.to raise_error(ArgumentError, /model_id/)

    expect do
      service.create_model(
        tenant_id: 'acct-1', actor_id: 'ml-admin', model_id: 'org/model-a',
        weight_license: 'MIT', model_role: 'unknown_role', vram_gb: 16
      )
    end.to raise_error(ArgumentError, /model_role/)

    [0, -4, '16', 16.5, nil].each do |invalid_vram|
      expect do
        service.create_model(
          tenant_id: 'acct-1', actor_id: 'ml-admin', model_id: 'org/model-a',
          weight_license: 'MIT', model_role: 'vision_ocr', vram_gb: invalid_vram
        )
      end.to raise_error(ArgumentError, /vram_gb/)
    end
  end

  it 'enforces degraded-mode cpu fallback, idempotency, locking, tenant isolation, and immutable usage ledger' do
    degraded_registry.set('acct-deg', true)
    degraded = service.create_model(
      tenant_id: 'acct-deg', actor_id: 'ml-admin', model_id: 'Qwen/Qwen3-4B-CPU',
      weight_license: 'Apache-2.0', model_role: 'triage_slm', vram_gb: 8
    )
    expect(degraded[:record][:payload]['serving_mode']).to eq('qwen3_4b_cpu_fallback')
    expect(degraded[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_model(
      tenant_id: 'acct-1', actor_id: 'ml-admin', model_id: 'org/moe-v2',
      weight_license: 'Apache-2.0', model_role: 'resolution_moe', vram_gb: 80,
      idempotency_key: 'idem-f79-1'
    )
    replay = service.create_model(
      tenant_id: 'acct-1', actor_id: 'ml-admin', model_id: 'org/moe-v2',
      weight_license: 'Apache-2.0', model_role: 'resolution_moe', vram_gb: 80,
      idempotency_key: 'idem-f79-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_model(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_model(
        tenant_id: 'acct-1', actor_id: 'ml-admin', id: first[:record][:id],
        expected_version: 9, vram_gb: 96
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_model(
      tenant_id: 'acct-1', actor_id: 'ml-admin', id: first[:record][:id],
      expected_version: first[:record][:version], model_role: 'vision_ocr', vram_gb: 64
    )
    expected_sha = Digest::SHA256.hexdigest('acct-1:org/moe-v2:Apache-2.0:vision_ocr:64')
    expect(updated[:record][:payload]['model_role']).to eq('vision_ocr')
    expect(updated[:record][:payload]['vram_gb']).to eq(64)
    expect(updated[:record][:payload]['license_audit_sha256']).to eq(expected_sha)
    expect(service.list_models(tenant_id: 'acct-1').length).to eq(1)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_model(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_model(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
