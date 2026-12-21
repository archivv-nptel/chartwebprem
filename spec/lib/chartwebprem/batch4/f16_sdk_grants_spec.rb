# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/auth_guard'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch4/f16_sdk_grants'

RSpec.describe Chartwebprem::Batch4::F16SdkGrants do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f16_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'issues a hashed API grant with frozen v1.0 SDK manifests and verifies token without persisting plaintext' do
    res = service.create_grant(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      name: 'Production TS Client',
      scopes: %w[read:conversations write:conversations],
      sdk_targets: %w[typescript ruby python],
      idempotency_key: 'idem-f16-1'
    )

    raw_token = res[:issued_token_once]
    expect(raw_token).to start_with('cwp_v1_')
    expect(res[:record][:payload].to_s).not_to include(raw_token)
    expect(res[:record][:payload]['token_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:record][:payload]['sdk_manifests'].keys).to contain_exactly('typescript', 'ruby', 'python')
    expect(res[:event]['specversion']).to eq('1.0')

    expect(service.verify_grant_token(tenant_id: 'acct-1', id: res[:record][:id], raw_token: raw_token)).to be(true)
    expect(service.verify_grant_token(tenant_id: 'acct-1', id: res[:record][:id], raw_token: 'cwp_v1_wrong')).to be(false)
  end

  it 'rejects unsupported scopes/targets and enforces Idempotency-Key, optimistic locking, tenant isolation, and immutable usage' do
    expect do
      service.create_grant(tenant_id: 'acct-1', actor_id: 'user-1', name: 'Bad', scopes: %w[root:all])
    end.to raise_error(ArgumentError, /Unsupported scopes/)

    expect do
      service.create_grant(tenant_id: 'acct-1', actor_id: 'user-1', name: 'Bad', scopes: %w[read:analytics], sdk_targets: %w[cobol])
    end.to raise_error(ArgumentError, /Unsupported sdk_targets/)

    first = service.create_grant(
      tenant_id: 'acct-1', actor_id: 'user-1', name: 'G1', scopes: %w[read:analytics], idempotency_key: 'idem-k'
    )
    replay = service.create_grant(
      tenant_id: 'acct-1', actor_id: 'user-1', name: 'G1', scopes: %w[read:analytics], idempotency_key: 'idem-k'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_grant(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_grant(
      tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1, scopes: %w[admin:sdk]
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_grant(
        tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1, scopes: %w[read:analytics]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_grant(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
