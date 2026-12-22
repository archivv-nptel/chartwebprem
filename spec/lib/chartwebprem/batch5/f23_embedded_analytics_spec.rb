# frozen_string_literal: true

require 'fileutils'
require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch5/f23_embedded_analytics'

RSpec.describe Chartwebprem::Batch5::F23EmbeddedAnalytics do
  let(:tmpdir) { Dir.mktmpdir('chartwebprem-f23-') }
  let(:sqlite_path) { File.join(tmpdir, 'f23.sqlite3') }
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

  after { FileUtils.rm_rf(tmpdir) }

  describe 'schedule CRUD and CloudEvents 1.0' do
    it 'creates, fetches, lists, updates with optimistic locking, and deletes without refunding usage' do
      created = service.create_schedule(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        name: 'Executive Weekly KPI',
        dashboard_id: 'dash-exec-01',
        cadence: 'weekly',
        recipients: ['ceo@example.com'],
        filters: { region: 'apac' }
      )

      schedule_id = created[:record][:id]
      expect(created[:feature_id]).to eq('R21-F23')
      expect(created[:event]['specversion']).to eq('1.0')
      expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
      expect(created[:event]['tenantid']).to eq('tenant-alpha')
      expect(created[:event]['subject']).to eq(schedule_id)

      fetched = service.get_schedule(tenant_id: 'tenant-alpha', id: schedule_id)
      expect(fetched[:payload]['cadence']).to eq('weekly')
      expect(service.list_schedules(tenant_id: 'tenant-alpha').size).to eq(1)

      updated = service.update_schedule(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        id: schedule_id,
        expected_version: 1,
        cadence: 'daily'
      )
      expect(updated[:record][:version]).to eq(2)
      expect(updated[:record][:payload]['cadence']).to eq('daily')
      expect(service.total_usage(tenant_id: 'tenant-alpha')).to eq(2)

      deleted = service.delete_schedule(tenant_id: 'tenant-alpha', id: schedule_id)
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: 'tenant-alpha')).to eq(2)
    end

    it 'replays idempotent create requests without creating duplicate records' do
      first = service.create_schedule(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        name: 'Daily Ops',
        dashboard_id: 'dash-ops-01',
        cadence: 'daily',
        idempotency_key: 'idem-key-001'
      )
      second = service.create_schedule(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        name: 'Daily Ops',
        dashboard_id: 'dash-ops-01',
        cadence: 'daily',
        idempotency_key: 'idem-key-001'
      )

      expect(second[:record][:id]).to eq(first[:record][:id])
      expect(service.list_schedules(tenant_id: 'tenant-alpha').size).to eq(1)
    end

    it 'rejects invalid cadences' do
      expect do
        service.create_schedule(
          tenant_id: 'tenant-alpha',
          actor_id: 'user-1',
          name: 'Bad Cadence',
          dashboard_id: 'dash-01',
          cadence: 'quarterly'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Invalid cadence/)
    end

    it 'raises ConflictError on stale optimistic lock version' do
      created = service.create_schedule(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        name: 'Hourly Pulse',
        dashboard_id: 'dash-02',
        cadence: 'hourly'
      )

      expect do
        service.update_schedule(
          tenant_id: 'tenant-alpha',
          actor_id: 'user-1',
          id: created[:record][:id],
          expected_version: 99,
          cadence: 'daily'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces cross-tenant isolation with NotFoundError' do
      created = service.create_schedule(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        name: 'Private Board Report',
        dashboard_id: 'dash-board-01',
        cadence: 'monthly'
      )

      expect do
        service.get_schedule(tenant_id: 'tenant-beta', id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end
  end

  describe 'embed JWT minting and verification' do
    let(:schedule_id) do
      service.create_schedule(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        name: 'Embedded Exec View',
        dashboard_id: 'dash-embed-01',
        cadence: 'daily'
      )[:record][:id]
    end

    it 'mints a valid RFC 7519 HS256 JWT and verifies tenant binding' do
      minted = service.mint_embed_token(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        id: schedule_id,
        ttl_seconds: 300
      )

      expect(minted[:token].split('.').length).to eq(3)
      expect(minted[:contract_version]).to eq(described_class::CONTRACT_VERSION)
      expect(minted[:event]['specversion']).to eq('1.0')

      verified = service.verify_embed_token(token: minted[:token], expected_tenant_id: 'tenant-alpha')
      expect(verified[:valid]).to be(true)
      expect(verified[:claims]['tenant_id']).to eq('tenant-alpha')
      expect(verified[:claims]['schedule_id']).to eq(schedule_id)
    end

    it 'sets static_kpi_fallback flag when tenant is in degraded mode' do
      degraded_registry.set('tenant-alpha', true)
      minted = service.mint_embed_token(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        id: schedule_id,
        ttl_seconds: 120
      )

      expect(minted[:degraded_mode]).to be(true)
      expect(minted[:static_kpi_fallback]).to be(true)
    end

    it 'rejects tampered JWT signatures' do
      minted = service.mint_embed_token(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        id: schedule_id,
        ttl_seconds: 300
      )
      parts = minted[:token].split('.')
      tampered = "#{parts[0]}.#{parts[1]}.#{parts[2].reverse}"

      expect do
        service.verify_embed_token(token: tampered, expected_tenant_id: 'tenant-alpha')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /Invalid JWT signature/)
    end

    it 'rejects JWT verification for the wrong tenant' do
      minted = service.mint_embed_token(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        id: schedule_id,
        ttl_seconds: 300
      )

      expect do
        service.verify_embed_token(token: minted[:token], expected_tenant_id: 'tenant-beta')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /tenant mismatch/)
    end

    it 'rejects expired embed JWTs' do
      minted = service.mint_embed_token(
        tenant_id: 'tenant-alpha',
        actor_id: 'user-1',
        id: schedule_id,
        ttl_seconds: 60
      )
      future_time = Time.now.utc + 120
      allow(Time).to receive(:now).and_return(future_time)

      expect do
        service.verify_embed_token(token: minted[:token], expected_tenant_id: 'tenant-alpha')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError, /expired/)
    end

    it 'rejects ttl_seconds greater than 900' do
      expect do
        service.mint_embed_token(
          tenant_id: 'tenant-alpha',
          actor_id: 'user-1',
          id: schedule_id,
          ttl_seconds: 901
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /900/)
    end

    it 'fails closed when signing secret is shorter than 32 bytes' do
      weak_service = described_class.new(repo: repo, signing_secret_provider: -> { 'too-short' })

      expect do
        weak_service.mint_embed_token(
          tenant_id: 'tenant-alpha',
          actor_id: 'user-1',
          id: schedule_id,
          ttl_seconds: 300
        )
      end.to raise_error(ArgumentError, /32 bytes/)
    end
  end
end
