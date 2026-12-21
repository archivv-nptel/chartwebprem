# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch6/f29_voice_tts'

RSpec.describe Chartwebprem::Batch6::F29VoiceTts do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f29_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  describe '#segment_vad_frames' do
    it 'returns contiguous speech segments meeting or exceeding threshold' do
      frames = [0.1, 0.2, 0.4, 0.8, 0.35, 0.1, 0.0, 0.6, 0.9]
      expect(service.segment_vad_frames(energy_frames: frames, threshold: 0.35)).to eq([[2, 4], [7, 8]])
    end

    it 'returns an empty array when frames are empty or below threshold' do
      expect(service.segment_vad_frames(energy_frames: [])).to eq([])
      expect(service.segment_vad_frames(energy_frames: [0.05, 0.1, 0.34], threshold: 0.35)).to eq([])
    end
  end

  describe '#chunk_text' do
    it 'deterministically splits multilingual text into sentence chunks' do
      expect(service.chunk_text('Hello world. How are you? Ready!')).to eq(['Hello world.', 'How are you?', 'Ready!'])
      expect(service.chunk_text('नमस्ते दुनिया। आप कैसे हैं?')).to eq(['नमस्ते दुनिया।', 'आप कैसे हैं?'])
      expect(service.chunk_text('こんにちは。お元気ですか？')).to eq(['こんにちは。', 'お元気ですか？'])
    end

    it 'rejects empty text with ArgumentError' do
      expect { service.chunk_text('   ') }.to raise_error(ArgumentError, /non-empty/)
    end
  end

  describe 'session lifecycle, resilience, and isolation' do
    it 'creates a session with CloudEvents 1.0, chunks, VAD segments, and SHA-256 digest' do
      res = service.create_session(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        locale: 'en-US',
        codec: 'opus',
        text: 'Welcome back. Your queue is clear.',
        energy_frames: [0.1, 0.5, 0.7, 0.2, 0.9],
        idempotency_key: 'idem-f29-1'
      )

      payload = res[:record][:payload]
      expect(res[:feature_id]).to eq('R21-F29')
      expect(res[:entity_key]).to eq('chartwebprem_audio_media_sessions_f29')
      expect(res[:contract_version]).to eq('contracts.audio.tts.http.v1')
      expect(payload['effective_codec']).to eq('opus')
      expect(payload['degraded_mode']).to be(false)
      expect(payload['tts_chunks']).to eq(['Welcome back.', 'Your queue is clear.'])
      expect(payload['vad_segments']).to eq([[1, 2], [4, 4]])
      expect(payload['content_digest_sha256']).to match(/\A[0-9a-f]{64}\z/)
      expect(res[:event]['specversion']).to eq('1.0')
      expect(res[:event]['type']).to eq('com.meridian.r21.r02_multilingual_tts_r10_voice_command_mode.v1')
    end

    it 'forces text_fallback codec when tenant is in degraded mode' do
      degraded_registry.set('acct-deg', true)
      res = service.create_session(
        tenant_id: 'acct-deg',
        actor_id: 'user-1',
        locale: 'es-ES',
        codec: 'pcm16',
        text: 'Hola mundo. Listo.'
      )

      payload = res[:record][:payload]
      expect(payload['requested_codec']).to eq('pcm16')
      expect(payload['effective_codec']).to eq('text_fallback')
      expect(payload['degraded_mode']).to be(true)
    end

    it 'rejects unsupported locale or codec with ArgumentError' do
      expect do
        service.create_session(
          tenant_id: 'acct-1', actor_id: 'user-1', locale: 'zz-ZZ', codec: 'opus', text: 'Hello.'
        )
      end.to raise_error(ArgumentError, /Unsupported locale/)

      expect do
        service.create_session(
          tenant_id: 'acct-1', actor_id: 'user-1', locale: 'en-US', codec: 'mp3', text: 'Hello.'
        )
      end.to raise_error(ArgumentError, /Unsupported codec/)
    end

    it 'enforces idempotency replay, optimistic locking, tenant isolation, and non-refundable usage ledger' do
      first = service.create_session(
        tenant_id: 'acct-1', actor_id: 'user-1', locale: 'fr-FR', codec: 'opus',
        text: 'Bonjour.', idempotency_key: 'idem-replay-1'
      )
      replay = service.create_session(
        tenant_id: 'acct-1', actor_id: 'user-1', locale: 'fr-FR', codec: 'opus',
        text: 'Bonjour.', idempotency_key: 'idem-replay-1'
      )
      expect(replay[:record][:id]).to eq(first[:record][:id])

      expect do
        service.get_session(tenant_id: 'acct-2', id: first[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      updated = service.update_session(
        tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1,
        codec: 'pcm16', text: 'Bonjour tout le monde.'
      )
      expect(updated[:record][:version]).to eq(2)
      expect(updated[:record][:payload]['effective_codec']).to eq('pcm16')

      expect do
        service.update_session(
          tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1,
          text: 'Stale write.'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

      usage_before = service.total_usage(tenant_id: 'acct-1')
      expect(usage_before).to be >= 2
      deleted = service.delete_session(tenant_id: 'acct-1', id: first[:record][:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
    end
  end
end
