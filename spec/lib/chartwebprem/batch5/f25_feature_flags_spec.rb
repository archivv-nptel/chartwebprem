# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/runtime_primitives'
require_relative '../../../../lib/chartwebprem/batch5/f25_feature_flags'

RSpec.describe Chartwebprem::Batch5::F25FeatureFlags do
  let(:tmpdir) { Dir.mktmpdir('f25_feature_flags_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }
  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }
  let(:actor_id) { 'actor-1' }

  after do
    FileUtils.rm_rf(tmpdir)
  end

  it 'exposes required feature constants' do
    expect(described_class::FEATURE_ID).to eq('R21-F25')
    expect(described_class::ENTITY_KEY).to eq('chartwebprem_experiment_assignments_f25')
    expect(described_class::EVENT_TYPE).to eq('com.meridian.r21.r16_feature_flags_controlled_rollout_sdk.v1')
    expect(described_class::CONTRACT_VERSION).to eq('contracts.telemetry.otel.v1')
  end

  it 'performs deterministic SHA-256 sticky bucketing across repeated evaluations' do
    created = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'checkout_v2',
      rollout_pct: 50,
      variants: { 'control' => 50, 'treatment' => 50 },
      default_variant: 'control'
    )
    flag_id = created[:record][:id]
    expected_bps = Digest::SHA256.hexdigest("#{tenant_a}:checkout_v2:user-42")[0, 8].to_i(16) % 10_000

    first = service.evaluate_flag(tenant_id: tenant_a, id: flag_id, subject_id: 'user-42')
    second = service.evaluate_flag(tenant_id: tenant_a, id: flag_id, subject_id: 'user-42')

    expect(first[:bucket_bps]).to eq(expected_bps)
    expect(second[:bucket_bps]).to eq(expected_bps)
    expect(second[:variant]).to eq(first[:variant])
    expect(second[:reason]).to eq(first[:reason])
    expect(first[:event]['specversion']).to eq('1.0')
    expect(first[:event]['type']).to eq(described_class::EVENT_TYPE)
    expect(first[:event]['tenantid']).to eq(tenant_a)
  end

  it 'applies allowlist override even when rollout_pct is 0' do
    created = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'beta_ui',
      rollout_pct: 0,
      variants: { 'control' => 20, 'beta' => 80 },
      allowlist: ['vip-user'],
      default_variant: 'control'
    )
    flag_id = created[:record][:id]

    vip_eval = service.evaluate_flag(tenant_id: tenant_a, id: flag_id, subject_id: 'vip-user')
    regular_eval = service.evaluate_flag(tenant_id: tenant_a, id: flag_id, subject_id: 'regular-user')

    expect(vip_eval[:enabled]).to be(true)
    expect(vip_eval[:variant]).to eq('beta')
    expect(vip_eval[:reason]).to eq('allowlist')
    expect(regular_eval[:enabled]).to be(false)
    expect(regular_eval[:variant]).to eq('control')
    expect(regular_eval[:reason]).to eq('holdback')
  end

  it 'forces default_variant when kill_switch is enabled' do
    created = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'payments_new',
      rollout_pct: 100,
      allowlist: ['vip-user'],
      kill_switch: true,
      default_variant: 'safe_control'
    )
    flag_id = created[:record][:id]

    evaluation = service.evaluate_flag(tenant_id: tenant_a, id: flag_id, subject_id: 'vip-user')

    expect(evaluation[:enabled]).to be(false)
    expect(evaluation[:variant]).to eq('safe_control')
    expect(evaluation[:reason]).to eq('kill_switch')
  end

  it 'forces default_variant when tenant is in degraded mode without affecting other tenants' do
    flag_a = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'search_ranker',
      rollout_pct: 100,
      default_variant: 'control'
    )[:record][:id]
    flag_b = service.create_flag(
      tenant_id: tenant_b,
      actor_id: actor_id,
      flag_key: 'search_ranker',
      rollout_pct: 100,
      default_variant: 'control'
    )[:record][:id]

    degraded_registry.set(tenant_a, true)

    eval_a = service.evaluate_flag(tenant_id: tenant_a, id: flag_a, subject_id: 'user-1')
    eval_b = service.evaluate_flag(tenant_id: tenant_b, id: flag_b, subject_id: 'user-1')

    expect(eval_a[:enabled]).to be(false)
    expect(eval_a[:variant]).to eq('control')
    expect(eval_a[:reason]).to eq('degraded_mode')
    expect(eval_a[:degraded_mode]).to be(true)

    expect(eval_b[:enabled]).to be(true)
    expect(eval_b[:variant]).to eq('treatment')
    expect(eval_b[:reason]).to eq('rollout')
    expect(eval_b[:degraded_mode]).to be(false)
  end

  it 'rejects invalid rollout_pct values and variant weights not summing to 100' do
    expect do
      service.create_flag(tenant_id: tenant_a, actor_id: actor_id, flag_key: 'bad_pct', rollout_pct: 101)
    end.to raise_error(ArgumentError, /rollout_pct/)

    expect do
      service.create_flag(tenant_id: tenant_a, actor_id: actor_id, flag_key: 'neg_pct', rollout_pct: -5)
    end.to raise_error(ArgumentError, /rollout_pct/)

    expect do
      service.create_flag(
        tenant_id: tenant_a,
        actor_id: actor_id,
        flag_key: 'bad_weights',
        rollout_pct: 50,
        variants: { 'control' => 40, 'treatment' => 40 }
      )
    end.to raise_error(ArgumentError, /sum to 100/)
  end

  it 'replays the same record for duplicate Idempotency-Key' do
    first = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'idem_flag',
      rollout_pct: 25,
      idempotency_key: 'idem-key-001'
    )
    second = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'idem_flag',
      rollout_pct: 25,
      idempotency_key: 'idem-key-001'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
    expect(service.list_flags(tenant_id: tenant_a).length).to eq(1)
  end

  it 'enforces optimistic locking with ConflictError on stale expected_version' do
    created = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'lock_flag',
      rollout_pct: 10
    )
    flag_id = created[:record][:id]

    updated = service.update_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      id: flag_id,
      expected_version: 1,
      rollout_pct: 60
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['rollout_pct']).to eq(60.0)

    expect do
      service.update_flag(
        tenant_id: tenant_a,
        actor_id: actor_id,
        id: flag_id,
        expected_version: 1,
        rollout_pct: 90
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'isolates records across tenants with NotFoundError' do
    created = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'secret_flag',
      rollout_pct: 50
    )
    flag_id = created[:record][:id]

    expect do
      service.get_flag(tenant_id: tenant_b, id: flag_id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.evaluate_flag(tenant_id: tenant_b, id: flag_id, subject_id: 'user-1')
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_flag(tenant_id: tenant_b, actor_id: actor_id, id: flag_id, expected_version: 1, rollout_pct: 100)
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.delete_flag(tenant_id: tenant_b, id: flag_id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'deletes flags without refunding the immutable usage ledger' do
    created = service.create_flag(
      tenant_id: tenant_a,
      actor_id: actor_id,
      flag_key: 'ephemeral_flag',
      rollout_pct: 20
    )
    flag_id = created[:record][:id]

    service.update_flag(tenant_id: tenant_a, actor_id: actor_id, id: flag_id, expected_version: 1, rollout_pct: 40)
    usage_before_delete = service.total_usage(tenant_id: tenant_a)
    expect(usage_before_delete).to eq(2)

    deleted = service.delete_flag(tenant_id: tenant_a, id: flag_id)
    expect(deleted).to eq(deleted: true, id: flag_id, feature_id: 'R21-F25')
    expect(service.total_usage(tenant_id: tenant_a)).to eq(usage_before_delete)
    expect do
      service.get_flag(tenant_id: tenant_a, id: flag_id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
