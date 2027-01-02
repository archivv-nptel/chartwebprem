# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Sovereign releases', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'build-1') }
  let(:secret) { SecureRandom.hex(32) }
  let(:signer) { Chartwebprem::SovereignManifest.new(account.id, secret) }
  let(:images) { ["offline/app@sha256:#{'a' * 64}"] }
  let(:files) { Chartwebprem::SovereignManifest::FILES.index_with { |name| Digest::SHA256.hexdigest(name) } }
  let(:manifest) { signer.pack('1.0.0', images, files) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_AIRGAP_ENABLED' => 'true',
                      "CHARTWEBPREM_AIRGAP_KEY_#{account.id}" => secret) { example.run }
  end

  def path(suffix = '')
    "/api/v2/chartwebprem/sovereign-bundle/releases#{suffix}?account_id=#{account.id}"
  end

  def register(data = manifest)
    post path, params: { schema_version: 1, manifest: data }, headers: headers, as: :json
    response.parsed_body
  end

  def change(row, input)
    patch path("/#{row.fetch('id')}"), headers: headers, params: input.merge(schema_version: 1, expected_version: row.fetch('version')), as: :json
    response.parsed_body
  end

  it 'records signed installation and rollback receipts and evaluates the boot budget' do
    row = register
    expect(response).to have_http_status(:created)
    pending = change(row, action_name: 'apply')
    receipt = signer.receipt(pending.fetch('plan'), 12_900)
    applied = change(pending, receipt: receipt)
    expect(applied).to include('stage' => 'applied', 'sla_met' => true)
    restore = change(applied, action_name: 'rollback')
    change(restore, receipt: receipt)
    expect(response).to have_http_status(:bad_request)
    restored = change(restore, receipt: signer.receipt(restore.fetch('plan'), 90_000))
    expect(restored).to include('stage' => 'rolled_back', 'sla_met' => false)
  end

  it 'deduplicates uploads, rejects stale writes and lists one release' do
    row = register
    expect(register).to include('replayed' => true, 'id' => row.fetch('id'))
    change(row, action_name: 'apply')
    change(row, action_name: 'apply')
    expect(response).to have_http_status(:conflict)
    get path, headers: headers
    expect(response.parsed_body.fetch('items').pluck('id')).to eq([row.fetch('id')])
  end

  it 'rejects tampering and another tenant even with the same secret' do
    register(Chartwebprem::SovereignManifest.new(account.id + 1, secret).pack('1.0.0', images, files))
    expect(response).to have_http_status(:bad_request)
    manifest['data']['files']['chart.tgz'] = '0' * 64
    register
    expect(response).to have_http_status(:bad_request)
  end

  it 'requires pinned images and the complete offline set' do
    expect { signer.pack('1.0.0', ['app:latest'], files) }.to raise_error(Chartwebprem::SovereignManifest::Invalid)
    expect { signer.pack('1.0.0', images, files.except('images.tar')) }.to raise_error(Chartwebprem::SovereignManifest::Invalid)
  end

  it 'allows discarding only an unused release' do
    row = register
    change(row, action_name: 'rollback')
    expect(response).to have_http_status(:conflict)
    delete path("/#{row.fetch('id')}"), headers: headers, params: { schema_version: 1, expected_version: 1 }, as: :json
    expect(response).to have_http_status(:no_content)
  end

  it 'binds snapshot integrity to the prior release and deployment target' do
    current = Digest::SHA256.hexdigest('current')
    prior = Digest::SHA256.hexdigest('prior')
    record = signer.checkpoint(current, prior, Digest::SHA256.hexdigest('snapshot'), 'cluster')
    expect(signer.open_envelope(record, 'checkpoint')).to include('current' => current, 'previous' => prior)
    %w[current previous checksum target].each do |field|
      changed = record.deep_dup
      changed['data'][field] = 'changed'
      expect { signer.open_envelope(changed, 'checkpoint') }.to raise_error(Chartwebprem::SovereignManifest::Invalid)
    end
  end

  it 'fails closed without the tenant key' do
    with_modified_env("CHARTWEBPREM_AIRGAP_KEY_#{account.id}" => nil) { register }
    expect(response).to have_http_status(:service_unavailable)
  end
end
