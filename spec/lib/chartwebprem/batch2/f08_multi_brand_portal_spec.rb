require 'rails_helper'

RSpec.describe Chartwebprem::Batch2::F08MultiBrandPortal, type: :request do
  let(:account) { create(:account) }
  let(:apac_portal) do
    created = service.create_portal(
      tenant_id: tenant,
      actor_id: actor.id,
      brand_name: 'Meridian APAC',
      domain: 'help.apac.meridian.example',
      capabilities: %w[read_articles search_index],
      theme: { accent: '#00BFA5' }
    )
    created[:record][:id]
  end
  let(:tenant) { account.id.to_s }
  let(:other) { create(:account) }
  let(:actor) { create(:user, account: account, role: :administrator) }
  let(:peer) { create(:user, account: other, role: :administrator) }
  let(:repo) { store_for(account, actor) }
  let(:healthy_service) { described_class.new(repo: store_for(other, peer), degraded_registry: degraded_registry) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  def store_for(owner, user)
    Chartwebprem::Persistence::DomainRepository.new(account: owner, user: user, feature: 'R21-F08', signing_secret: SecureRandom.hex(32))
  end

  it 'creates a valid multi-brand portal with capability manifest, SHA-256 checksum, CloudEvent 1.0, and SSE stream' do
    result = service.create_portal(
      tenant_id: tenant,
      actor_id: actor.id,
      brand_name: 'Meridian EMEA',
      domain: 'help.emea.meridian.example',
      capabilities: %w[read_articles render_theme custom_domain],
      theme: { primary_color: '#1A73E8' },
      abi_version: 'v1',
      runtime: 'wasm',
      idempotency_key: 'idem-f08-001'
    )

    expect(result).to include(feature_id: 'R21-F08', entity_key: described_class::ENTITY_KEY)
    expect(result[:record][:payload]['capabilities']).to eq(%w[custom_domain read_articles render_theme])
    expect(result[:record][:payload]['bundle_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(result[:event]['specversion']).to eq('1.0')
    expect(result[:event]['type']).to eq(described_class::EVENT_TYPE)
    expect(result[:latency_ms]).to be >= 0.0

    sse = service.portal_stream(tenant_id: tenant, id: result[:record][:id])
    expect(sse).to include('event: portal.lifecycle', '"hook":"init"', '"hook":"teardown"')
  end

  it 'rejects unauthorized or undeclared capabilities with ArgumentError' do
    expect do
      service.create_portal(
        tenant_id: tenant,
        actor_id: actor.id,
        brand_name: 'Unsafe Brand',
        domain: 'help.unsafe.example',
        capabilities: %w[read_articles shell_exec]
      )
    end.to raise_error(ArgumentError, /Unauthorized capabilities/i)
  end

  it 'executes deterministic lifecycle hooks in order' do
    id = apac_portal

    expect do
      service.execute_isolate_hook(tenant_id: tenant, actor_id: actor.id, id: id, hook: 'render')
    end.to raise_error(ArgumentError, /Invalid lifecycle transition/i)

    init_res = service.execute_isolate_hook(tenant_id: tenant, actor_id: actor.id, id: id, hook: 'init')
    expect(init_res[:hook]).to eq('init')
    expect(init_res[:record][:payload]['isolate_status']).to eq('initialized')

    mount_res = service.execute_isolate_hook(tenant_id: tenant, actor_id: actor.id, id: id, hook: 'mount')
    expect(mount_res[:record][:payload]['isolate_status']).to eq('mounted')

    render_res = service.execute_isolate_hook(
      tenant_id: tenant, actor_id: actor.id, id: id, hook: 'render', context: { locale: 'en-IN' }
    )
    expect(render_res[:record][:payload]['isolate_status']).to eq('rendered')

    teardown_res = service.execute_isolate_hook(tenant_id: tenant, actor_id: actor.id, id: id, hook: 'teardown')
    expect(teardown_res[:record][:payload]['isolate_status']).to eq('terminated')
    expect(teardown_res[:record][:payload]['lifecycle_history'].map { |h| h['hook'] })
      .to eq(%w[init mount render teardown])
  end

  it 'projects terminated portals through both ABI lenses' do
    id = apac_portal
    teardown_res = %w[init mount render teardown].map do |hook|
      service.execute_isolate_hook(tenant_id: tenant, actor_id: actor.id, id: id, hook: hook)
    end.last
    v1 = service.project_abi_lens(teardown_res[:record], abi_version: 'v1')
    expect(v1[:payload]['abi_version']).to eq('v1')
    expect(v1[:payload]['brand_name']).to eq('Meridian APAC')
    expect(v1[:payload]['domain']).to eq('help.apac.meridian.example')

    v2 = service.project_abi_lens(teardown_res[:record], abi_version: 'v2')
    expect(v2[:payload]['abi_version']).to eq('v2')
    expect(v2[:payload].dig('identity', 'brand_name')).to eq('Meridian APAC')
    expect(v2[:payload].dig('sandbox', 'capabilities')).to eq(%w[read_articles search_index])
    expect(v2[:payload].dig('lifecycle', 'current_hook')).to eq('teardown')
  end

  it 'serves static fallback in degraded mode without affecting other tenants' do
    degraded_registry.set(tenant, true)

    created = service.create_portal(
      tenant_id: tenant,
      actor_id: actor.id,
      brand_name: 'Fallback Brand',
      domain: 'help.fallback.example',
      capabilities: %w[read_articles]
    )
    expect(created[:degraded_mode]).to be(true)
    expect(created[:record][:payload]['isolate_status']).to eq('static_fallback')
    expect(created[:record][:payload]['static_html_shell']).to include('data-mode="static-fallback"')

    hook_res = service.execute_isolate_hook(
      tenant_id: tenant, actor_id: actor.id, id: created[:record][:id], hook: 'init'
    )
    expect(hook_res[:degraded_mode]).to be(true)
    expect(hook_res[:static_fallback]).to include('Fallback Brand')

    healthy = healthy_service.create_portal(
      tenant_id: other.id.to_s,
      actor_id: peer.id,
      brand_name: 'Healthy Brand',
      domain: 'help.healthy.example',
      capabilities: %w[read_articles]
    )
    expect(healthy[:degraded_mode]).to be(false)
    expect(healthy[:record][:payload]['isolate_status']).to eq('scheduled')
  end

  it 'replays identical record on duplicate Idempotency-Key without creating a second row' do
    first = service.create_portal(
      tenant_id: tenant, actor_id: actor.id, brand_name: 'Brand A',
      domain: 'help.a.example', capabilities: %w[read_articles], idempotency_key: 'idem-dup-f08'
    )
    second = service.create_portal(
      tenant_id: tenant, actor_id: actor.id, brand_name: 'Brand A',
      domain: 'help.a.example', capabilities: %w[read_articles], idempotency_key: 'idem-dup-f08'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
    expect(service.list_portals(tenant_id: tenant).length).to eq(1)
  end

  it 'enforces optimistic locking (ConflictError) and cross-tenant isolation (NotFoundError)' do
    created = service.create_portal(
      tenant_id: tenant, actor_id: actor.id, brand_name: 'V1 Brand',
      domain: 'help.v1.example', capabilities: %w[read_articles]
    )
    id = created[:record][:id]

    expect do
      service.get_portal(tenant_id: other.id.to_s, id: id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_portal(
      tenant_id: tenant, actor_id: actor.id, id: id, expected_version: 1,
      brand_name: 'V2 Brand', domain: 'help.v2.example', capabilities: %w[read_articles render_theme]
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_portal(
        tenant_id: tenant, actor_id: actor.id, id: id, expected_version: 1,
        brand_name: 'Stale Brand', domain: 'help.stale.example', capabilities: %w[read_articles]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'deletes portal without refunding the immutable usage ledger' do
    created = service.create_portal(
      tenant_id: tenant, actor_id: actor.id, brand_name: 'Temp Brand',
      domain: 'help.temp.example', capabilities: %w[read_articles]
    )
    expect(service.total_usage(tenant_id: tenant)).to eq(1)

    service.delete_portal(tenant_id: tenant, id: created[:record][:id])
    expect(service.total_usage(tenant_id: tenant)).to eq(1)
    expect do
      service.get_portal(tenant_id: tenant, id: created[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
