require 'rails_helper'

RSpec.describe Chartwebprem::Batch1::F04SlaRouting, type: :request do
  subject(:service) do
    described_class.new(
      repository: repository,
      signing_secret_provider: -> { signing_secret },
      primary_evaluator: primary_evaluator
    )
  end

  let(:account) { create(:account) }
  let(:signing_secret) { 's' * 40 }
  let(:primary_evaluator) { nil }
  let(:valid_policy_params) do
    {
      name: 'Enterprise Critical SLA',
      priority: 'critical',
      first_response_minutes: 15,
      resolution_minutes: 120,
      warning_threshold_pct: 80,
      routing_targets: { 'L3' => 'sre-pager' }
    }
  end
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:tenant_a) { account.id.to_s }
  let(:tenant_b) { create(:account).id.to_s }
  let(:actor_id) { admin.id }
  let(:repository) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: 'R21-F04', signing_secret: signing_secret)
  end

  describe 'CRUD lifecycle' do
    it 'creates, reads and lists an SLA policy' do
      created = service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params)
      expect(created).to include(entity_key: 'chartwebprem_core_f04_state_f04', version: 1)
      expect(created[:event]).to include('specversion' => '1.0', 'type' => 'com.meridian.r21.sla_timers_escalation_routing.v1')

      fetched = service.get_policy(tenant_id: tenant_a, id: created[:id])
      expect(fetched[:payload]['name']).to eq('Enterprise Critical SLA')
      expect(fetched[:payload]['routing_targets']['L3']).to eq('sre-pager')

      listed = service.list_policies(tenant_id: tenant_a)
      expect(listed.map { |r| r[:id] }).to include(created[:id])
    end

    it 'checks the updated window and preserves the usage record on deletion' do
      created = service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params)
      updated = service.update_policy(
        tenant_id: tenant_a, actor_id: actor_id, id: created[:id],
        expected_version: 1, params: { name: 'Enterprise P0 SLA', first_response_minutes: 10 }
      )
      expect(updated[:version]).to eq(2)
      expect(updated[:payload]['name']).to eq('Enterprise P0 SLA')
      expect(updated[:payload]['first_response_minutes']).to eq(10)

      deleted = service.delete_policy(tenant_id: tenant_a, actor_id: actor_id, id: created[:id])
      expect(deleted[:deleted]).to be(true)
      expect(deleted[:usage_refunded]).to be(false)
      expect { service.get_policy(tenant_id: tenant_a, id: created[:id]) }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'never refunds usage ledger when a policy is deleted' do
      created = service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params)
      usage_before = service.total_usage(tenant_id: tenant_a)
      expect(usage_before).to eq(1)

      service.delete_policy(tenant_id: tenant_a, actor_id: actor_id, id: created[:id])
      expect(service.total_usage(tenant_id: tenant_a)).to eq(usage_before)
    end

    it 'raises ConflictError on optimistic locking version mismatch' do
      created = service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params)
      service.update_policy(
        tenant_id: tenant_a, actor_id: actor_id, id: created[:id],
        expected_version: 1, params: { name: 'Updated Once' }
      )

      expect do
        service.update_policy(
          tenant_id: tenant_a, actor_id: actor_id, id: created[:id],
          expected_version: 1, params: { name: 'Stale Update' }
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'replays idempotent policy creation without duplicating rows' do
      first = service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params, idempotency_key: 'idem-001')
      second = service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params, idempotency_key: 'idem-001')

      expect(second[:id]).to eq(first[:id])
      expect(service.list_policies(tenant_id: tenant_a).length).to eq(1)
    end

    it 'rejects invalid policy inputs with ValidationError' do
      expect do
        service.create_policy(tenant_id: tenant_a, actor_id: actor_id,
                              params: { name: '', priority: 'critical', first_response_minutes: 10, resolution_minutes: 60 })
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)

      expect do
        service.create_policy(tenant_id: tenant_a, actor_id: actor_id,
                              params: { name: 'Bad', priority: 'urgent', first_response_minutes: 10, resolution_minutes: 60 })
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)

      expect do
        service.create_policy(tenant_id: tenant_a, actor_id: actor_id,
                              params: { name: 'Bad Window', priority: 'high', first_response_minutes: 60, resolution_minutes: 30 })
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
    end
  end

  describe 'cross-tenant isolation' do
    it 'prevents tenant B from reading, listing, updating, or deleting tenant A policies' do
      policy = service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params)

      expect(service.list_policies(tenant_id: tenant_b)).to be_empty
      expect { service.get_policy(tenant_id: tenant_b, id: policy[:id]) }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
      expect { service.update_policy(tenant_id: tenant_b, actor_id: actor_id, id: policy[:id], expected_version: 1, params: { name: 'Hijack' }) }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
      expect { service.delete_policy(tenant_id: tenant_b, actor_id: actor_id, id: policy[:id]) }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end
  end

  describe 'evaluate_escalation' do
    let!(:policy) { service.create_policy(tenant_id: tenant_a, actor_id: actor_id, params: valid_policy_params) }
    let(:created_at) { '2026-12-20T10:00:00Z' }

    it 'computes breached SLA timers and verifiable source-span grounding' do
      source_text = 'Customer reports production outage and executive legal escalation requested.'
      result = service.evaluate_escalation(
        tenant_id: tenant_a, actor_id: actor_id,
        params: {
          policy_id: policy[:id],
          source_text: source_text,
          created_at: created_at,
          evaluated_at: '2026-12-20T10:30:00Z'
        }
      )

      payload = result[:payload]
      expect(payload['timers']['first_response_due_at']).to eq('2026-12-20T10:15:00Z')
      expect(payload['timers']['resolution_due_at']).to eq('2026-12-20T12:00:00Z')
      expect(payload['timers']['first_response_remaining_seconds']).to eq(-900)
      expect(payload).to include('breach_state' => 'breached', 'escalation_tier' => 'EXECUTIVE')
      expect(payload['confidence']).to be_between(0.0, 1.0)

      span = payload['source_spans'].first
      excerpt = source_text[span['start_offset']...span['end_offset']]
      expect(excerpt).to eq(span['excerpt'])
      expect(span['sha256']).to eq(Digest::SHA256.hexdigest(excerpt))
    end

    it 'detects warning state before breach' do
      result = service.evaluate_escalation(
        tenant_id: tenant_a, actor_id: actor_id,
        params: {
          policy_id: policy[:id],
          source_text: 'Minor follow-up status check on open ticket.',
          created_at: created_at,
          evaluated_at: '2026-12-20T10:13:00Z'
        }
      )

      expect(result[:payload]['breach_state']).to eq('warning')
      expect(result[:payload]['escalation_tier']).to eq('L2')
    end

    it 'falls back automatically to fast heuristic when tenant is in degraded mode' do
      calls = 0
      degraded_service = described_class.new(
        repository: repository,
        signing_secret_provider: -> { signing_secret },
        primary_evaluator: lambda { |**_args|
          calls += 1
          { escalation_tier: 'L3', confidence: 0.91 }
        }
      )
      degraded_service.set_degraded_mode(tenant_id: tenant_a, enabled: true)

      result = degraded_service.evaluate_escalation(
        tenant_id: tenant_a, actor_id: actor_id,
        params: {
          policy_id: policy[:id],
          source_text: 'Critical p0 outage impacting login.',
          created_at: created_at,
          evaluated_at: '2026-12-20T10:05:00Z'
        }
      )

      expect(calls).to eq(0)
      expect(result[:payload]['fallback_used']).to be(true)
      expect(result[:payload]['engine_mode']).to eq('heuristic_fallback')
      expect(result[:payload]['confidence']).to be_between(0.0, 1.0)
      expect(degraded_service.degraded_mode?(tenant_id: tenant_b)).to be(false)
    end

    it 'clamps primary evaluator confidence to 0.0..1.0' do
      clamped_service = described_class.new(
        repository: repository,
        signing_secret_provider: -> { signing_secret },
        primary_evaluator: ->(**_args) { { escalation_tier: 'L2', confidence: 1.75 } }
      )

      result = clamped_service.evaluate_escalation(
        tenant_id: tenant_a, actor_id: actor_id,
        params: {
          policy_id: policy[:id],
          source_text: 'Customer asking for urgent update.',
          created_at: created_at,
          evaluated_at: '2026-12-20T10:05:00Z'
        }
      )

      expect(result[:payload]['engine_mode']).to eq('r38_structured_output')
      expect(result[:payload]['confidence']).to eq(1.0)
    end
  end
end
