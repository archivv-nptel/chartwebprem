# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch15/f71_pii_pci_redaction_vault'

RSpec.describe Chartwebprem::Batch15::F71PiiPciRedactionVault do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f71_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:vault_secret) { 'a' * 40 }
  let(:service) { described_class.new(repo: repo, vault_secret: vault_secret, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'redacts PAN and SSN, preserves allowlisted order IDs, and encrypts raw payload with AES-256-GCM' do
    res = service.create_redaction(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_ref: 'conv-71',
      raw_text: 'Order ORD-12345678901234 card 4111-2222-3333-4444 SSN 123-45-6789',
      hipaa_vault_enabled: true, idempotency_key: 'idem-f71-1'
    )
    payload = res[:record][:payload]
    expect(payload['redacted_text']).to include('ORD-12345678901234')
    expect(payload['redacted_text']).to include('[REDACTED-PAN]')
    expect(payload['redacted_text']).to include('[REDACTED-SSN]')
    expect(payload['redacted_text']).not_to include('4111-2222-3333-4444')
    expect(payload['redacted_text']).not_to include('123-45-6789')
    expect(payload['vault_cipher']).to eq('aes-256-gcm')
    expect(payload['vault_ciphertext_b64']).not_to be_empty
    expect(payload['vault_tag_b64']).not_to be_empty
  end

  it 'enforces degraded regex mode, idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_redaction(
      tenant_id: 'acct-deg', actor_id: 'agent-1', conversation_ref: 'conv-deg',
      raw_text: 'SSN 123-45-6789', hipaa_vault_enabled: false
    )
    expect(deg[:record][:payload]['redaction_mode']).to eq('strict_regex_only')

    first = service.create_redaction(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_ref: 'conv-2',
      raw_text: 'Card 4111222233334444', idempotency_key: 'idem-1'
    )
    replay = service.create_redaction(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_ref: 'conv-2',
      raw_text: 'Card 4111222233334444', idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_redaction(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_redaction(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id], expected_version: 9, hipaa_vault_enabled: false
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_redaction(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
