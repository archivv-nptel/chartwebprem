# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch12/f60_multilingual_translation'

RSpec.describe Chartwebprem::Batch12::F60MultilingualTranslation do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f60_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'preserves brand glossary terms verbatim and sets show_original_toggle with CloudEvents envelope' do
    res = service.create_translation(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      conversation_id: 'conv-100',
      channel: 'chat',
      source_lang: 'en',
      target_lang: 'es',
      original_text: 'Welcome to Meridian Cloud Suite support',
      brand_glossary_terms: ['Meridian Cloud', 'UnusedTerm'],
      show_original_toggle: true,
      idempotency_key: 'idem-f60-1'
    )

    payload = res[:record][:payload]
    expect(payload['locked_terms']).to eq(['Meridian Cloud'])
    expect(payload['translated_text']).to include('Meridian Cloud')
    expect(payload['translated_text']).to eq('[es] Welcome to Meridian Cloud Suite support')
    expect(payload['show_original_toggle']).to be(true)
    expect(payload['translation_mode']).to eq('glossary_locked_realtime')
    expect(payload['degraded_mode']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'validates channel, supports degraded original_text_only, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_translation(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        conversation_id: 'conv-bad',
        channel: 'sms',
        source_lang: 'en',
        target_lang: 'fr',
        original_text: 'Hello'
      )
    end.to raise_error(ArgumentError, /Unsupported channel/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_translation(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      conversation_id: 'conv-deg',
      channel: 'voice',
      source_lang: 'en',
      target_lang: 'de',
      original_text: 'Please hold for Meridian support'
    )
    expect(deg[:record][:payload]['translated_text']).to eq('Please hold for Meridian support')
    expect(deg[:record][:payload]['translation_mode']).to eq('original_text_only')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_translation(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      conversation_id: 'conv-idem',
      channel: 'chat',
      source_lang: 'en',
      target_lang: 'ja',
      original_text: 'Order confirmed',
      idempotency_key: 'idem-1'
    )
    replay = service.create_translation(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      conversation_id: 'conv-idem',
      channel: 'chat',
      source_lang: 'en',
      target_lang: 'ja',
      original_text: 'Order confirmed',
      idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_translation(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_translation(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 9,
        target_lang: 'ko'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_translation(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
