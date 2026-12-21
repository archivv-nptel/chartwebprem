# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch10/f50_customer_portal'

RSpec.describe Chartwebprem::Batch10::F50CustomerPortal do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f50_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'grants org-wide visibility to org_admin and cio_viewer while restricting member' do
    cio = service.create_portal(
      tenant_id: 'acct-1', actor_id: 'admin-1', org_id: 'org-acme', portal_slug: 'acme-cio',
      org_role: 'cio_viewer', sso_required: true, shared_ticket_ids: %w[tkt-1 tkt-2 tkt-2], idempotency_key: 'idem-f50-cio'
    )
    expect(cio[:record][:payload]['org_wide_visibility']).to be(true)
    expect(cio[:record][:payload]['shared_ticket_count']).to eq(2)
    expect(cio[:record][:payload]['portal_mode']).to eq('full_self_serve')
    expect(cio[:record][:payload]['degraded_mode']).to be(false)
    expect(cio[:event]['specversion']).to eq('1.0')
    expect(cio[:event]['type']).to eq(described_class::EVENT_TYPE)

    org_admin = service.create_portal(
      tenant_id: 'acct-1', actor_id: 'admin-1', org_id: 'org-acme', portal_slug: 'acme-admin',
      org_role: 'org_admin', shared_ticket_ids: %w[tkt-3]
    )
    expect(org_admin[:record][:payload]['org_wide_visibility']).to be(true)
    expect(org_admin[:record][:payload]['shared_ticket_count']).to eq(1)

    member = service.create_portal(
      tenant_id: 'acct-1', actor_id: 'admin-1', org_id: 'org-acme', portal_slug: 'acme-member',
      org_role: 'member', shared_ticket_ids: %w[tkt-4]
    )
    expect(member[:record][:payload]['org_wide_visibility']).to be(false)
    expect(member[:record][:payload]['sso_required']).to be(true)
  end

  it 'enforces org_id RLS, validation, degraded mode, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_portal(
        tenant_id: 'acct-1', actor_id: 'admin-1', org_id: 'org-1', portal_slug: 'bad-role', org_role: 'super_guest'
      )
    end.to raise_error(ArgumentError, /Invalid org_role/)

    expect do
      service.create_portal(
        tenant_id: 'acct-1', actor_id: 'admin-1', org_id: ' ', portal_slug: 'slug', org_role: 'member'
      )
    end.to raise_error(ArgumentError, /org_id is required/)

    expect do
      service.create_portal(
        tenant_id: 'acct-1', actor_id: 'admin-1', org_id: 'org-1', portal_slug: '', org_role: 'member'
      )
    end.to raise_error(ArgumentError, /portal_slug is required/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_portal(
      tenant_id: 'acct-deg', actor_id: 'admin-1', org_id: 'org-deg', portal_slug: 'deg-portal', org_role: 'org_admin'
    )
    expect(deg[:record][:payload]['portal_mode']).to eq('portal_read_only')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_portal(
      tenant_id: 'acct-1', actor_id: 'admin-1', org_id: 'org-alpha', portal_slug: 'alpha-portal',
      org_role: 'member', shared_ticket_ids: %w[tkt-10], idempotency_key: 'idem-f50-1'
    )
    replay = service.create_portal(
      tenant_id: 'acct-1', actor_id: 'admin-1', org_id: 'org-alpha', portal_slug: 'alpha-portal',
      org_role: 'member', shared_ticket_ids: %w[tkt-10], idempotency_key: 'idem-f50-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    allowed = service.get_portal_for_org(tenant_id: 'acct-1', id: first[:record][:id], requester_org_id: 'org-alpha')
    expect(allowed[:id]).to eq(first[:record][:id])

    expect do
      service.get_portal_for_org(tenant_id: 'acct-1', id: first[:record][:id], requester_org_id: 'org-beta')
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, /Cross-org portal access denied/)

    expect do
      service.get_portal(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_portal(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1,
      org_role: 'org_admin', shared_ticket_ids: %w[tkt-10 tkt-11]
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['org_wide_visibility']).to be(true)
    expect(updated[:record][:payload]['shared_ticket_count']).to eq(2)

    expect do
      service.update_portal(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1, org_role: 'member'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    deleted = service.delete_portal(tenant_id: 'acct-1', id: first[:record][:id])
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
