# frozen_string_literal: true

require 'fileutils'
require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/runtime_primitives'
require_relative '../../../../lib/chartwebprem/batch3/f12_mcp_gateway'

RSpec.describe Chartwebprem::Batch3::F12McpGateway do
  let(:tmpdir) { Dir.mktmpdir('r21_f12_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f12.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:signing_secret) { SecureRandom.hex(32) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) do
    described_class.new(
      repo: repo,
      signing_secret_provider: -> { signing_secret },
      degraded_registry: degraded_registry
    )
  end

  let(:tool_schema) do
    {
      'type' => 'object',
      'required' => %w[ticket_id priority],
      'additionalProperties' => false,
      'properties' => {
        'ticket_id' => { 'type' => 'string' },
        'priority' => { 'type' => 'integer', 'enum' => [1, 2, 3] },
        'score' => { 'type' => 'number' },
        'notify' => { 'type' => 'boolean' },
        'tags' => { 'type' => 'array' },
        'metadata' => { 'type' => 'object' }
      }
    }
  end

  let(:valid_args) do
    {
      'ticket_id' => 'T-1042',
      'priority' => 2,
      'score' => 0.91,
      'notify' => true,
      'tags' => %w[vip billing],
      'metadata' => { 'channel' => 'web' }
    }
  end

  after do
    FileUtils.rm_rf(tmpdir)
  end

  def cap_token(tenant_id: 'tenant-a', actor_id: 'actor-1', tool_name: 'tickets.update', expires_in: 300)
    service.issue_capability_token(
      tenant_id: tenant_id,
      actor_id: actor_id,
      tool_name: tool_name,
      expires_in: expires_in
    )
  end

  describe 'constants' do
    it 'exposes expected contract identifiers' do
      expect(described_class::FEATURE_ID).to eq('R21-F12')
      expect(described_class::ENTITY_KEY).to eq('chartwebprem_mcp_tool_invocations_f12')
      expect(described_class::EVENT_TYPE).to eq('com.meridian.r21.typed_mcp_server_tool_schema_contract.v1')
      expect(described_class::CONTRACT_VERSION).to eq('contracts.mcp.gateway.v1')
    end
  end

  describe '#create_tool_invocation' do
    it 'executes valid schema invocation with capability token and emits CloudEvent 1.0' do
      result = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token
      )

      expect(result[:feature_id]).to eq('R21-F12')
      expect(result[:contract_version]).to eq('contracts.mcp.gateway.v1')
      expect(result[:latency_ms]).to be_a(Numeric)
      expect(result[:latency_ms]).to be >= 0
      expect(result[:record][:payload]['state']).to eq('executed')
      expect(result[:record][:payload]['executed']).to be(true)

      event = result[:event]
      expect(event['specversion']).to eq('1.0')
      expect(event['type']).to eq(described_class::EVENT_TYPE)
      expect(event['tenantid']).to eq('tenant-a')
      expect(event['subject']).to eq(result[:record][:id])
      expect(service.total_usage(tenant_id: 'tenant-a')).to eq(1)
    end

    it 'replays identically for the same Idempotency-Key' do
      first = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token,
        idempotency_key: 'idem-f12-001'
      )
      replayed = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token,
        idempotency_key: 'idem-f12-001'
      )

      expect(replayed[:record][:id]).to eq(first[:record][:id])
    end

    it 'rejects missing required fields, wrong types, invalid enum, and unknown properties' do
      expect do
        service.validate_schema!(schema: tool_schema, arguments: { 'ticket_id' => 'T-1' })
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Missing required argument: priority/)

      expect do
        service.validate_schema!(schema: tool_schema, arguments: { 'ticket_id' => 'T-1', 'priority' => 'high' })
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /must be of type integer/)

      expect do
        service.validate_schema!(schema: tool_schema, arguments: { 'ticket_id' => 'T-1', 'priority' => 9 })
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /must be one of 1, 2, 3/)

      expect do
        service.validate_schema!(schema: tool_schema, arguments: { 'ticket_id' => 'T-1', 'priority' => 1, 'extra' => true })
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Unexpected argument/)
    end

    it 'rejects missing, tampered, expired, or mismatched capability tokens and short signing secrets' do
      valid_token = cap_token
      tampered = "#{valid_token[0...-2]}zz"

      expect do
        service.verify_capability_token!(token: nil, tenant_id: 'tenant-a', tool_name: 'tickets.update')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)

      expect do
        service.verify_capability_token!(token: tampered, tenant_id: 'tenant-a', tool_name: 'tickets.update')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /signature/)

      expect do
        service.verify_capability_token!(token: cap_token(expires_in: -10), tenant_id: 'tenant-a', tool_name: 'tickets.update')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /expired/)

      expect do
        service.verify_capability_token!(token: valid_token, tenant_id: 'tenant-b', tool_name: 'tickets.update')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /tenant mismatch/)

      expect do
        service.verify_capability_token!(token: valid_token, tenant_id: 'tenant-a', tool_name: 'tickets.delete')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /tool mismatch/)

      weak_service = described_class.new(repo: repo, signing_secret_provider: -> { 'too-short' })
      expect do
        weak_service.issue_capability_token(tenant_id: 'tenant-a', actor_id: 'actor-1', tool_name: 'tickets.update')
      end.to raise_error(ArgumentError, /32 bytes/)
    end

    it 'blocks mutating tools in degraded mode with deterministic read-only fallback' do
      degraded_registry.set('tenant-a', true)

      blocked = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token,
        mutating: true
      )

      expect(blocked[:blocked]).to be(true)
      expect(blocked[:degraded_mode]).to be(true)
      expect(blocked[:fallback]).to eq('read_only')
      expect(service.list_invocations(tenant_id: 'tenant-a')).to be_empty

      allowed = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token,
        mutating: false
      )
      expect(allowed[:record][:payload]['state']).to eq('executed')
    end
  end

  describe 'HITL approval state machine, optimistic locking, isolation, and ledger' do
    it 'transitions pending_approval invocation to approved and executed' do
      created = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token(actor_id: 'agent-1'),
        mutating: true,
        requires_approval: true
      )
      expect(created[:record][:payload]['state']).to eq('pending_approval')
      expect(created[:record][:payload]['executed']).to be(false)

      approved = service.approve_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'admin-1',
        id: created[:record][:id],
        expected_version: created[:record][:version],
        decision_note: 'verified'
      )
      expect(approved[:record][:payload]['state']).to eq('approved')
      expect(approved[:record][:payload]['executed']).to be(true)
      expect(approved[:record][:version]).to eq(2)
    end

    it 'transitions pending_approval invocation to rejected without executing' do
      created = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token(actor_id: 'agent-1'),
        mutating: true,
        requires_approval: true
      )

      rejected = service.reject_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'admin-1',
        id: created[:record][:id],
        expected_version: created[:record][:version],
        decision_note: 'insufficient context'
      )
      expect(rejected[:record][:payload]['state']).to eq('rejected')
      expect(rejected[:record][:payload]['executed']).to be(false)
    end

    it 'enforces optimistic locking with ConflictError' do
      created = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token
      )

      expect do
        service.update_invocation(
          tenant_id: 'tenant-a',
          actor_id: 'actor-1',
          id: created[:record][:id],
          expected_version: 99,
          arguments: valid_args.merge('priority' => 3)
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces cross-tenant isolation with NotFoundError' do
      created = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token
      )

      expect do
        service.get_invocation(tenant_id: 'tenant-b', id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'never refunds usage ledger on delete' do
      created = service.create_tool_invocation(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        tool_name: 'tickets.update',
        schema: tool_schema,
        arguments: valid_args,
        capability_token: cap_token
      )
      usage_before = service.total_usage(tenant_id: 'tenant-a')

      deleted = service.delete_invocation(tenant_id: 'tenant-a', id: created[:record][:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: 'tenant-a')).to eq(usage_before)
    end
  end
end
