# frozen_string_literal: true

require 'active_support/all'
require 'webmock/rspec'
require_relative '../../../lib/chartwebprem/runtime_primitives'
require_relative '../../../lib/chartwebprem/voice_provider'

RSpec.describe Chartwebprem::VoiceProvider do
  subject(:provider) { described_class.new(27) }

  let(:session) { { id: SecureRandom.uuid, text: 'नमस्ते', locale: 'hi-IN' } }
  let(:request_id) { SecureRandom.hex(32) }
  let(:token) { SecureRandom.hex(32) }
  let(:tts) { 'https://r02.example.test/speech' }
  let(:commands) { 'https://r10.example.test/command' }
  let(:audio) { Base64.strict_encode64('OggS---OpusHead---') }
  let(:receipt) do
    { contract: described_class::COMMAND, session_id: session[:id], request_id: request_id,
      tenant_id: 27, intent: 'stop', confidence: 0.96, vad: 'silero' }
  end

  around do |example|
    config = { 'CHARTWEBPREM_VOICE_ENABLED' => 'true', 'CHARTWEBPREM_R02_URL' => tts, 'CHARTWEBPREM_R10_URL' => commands,
               'CHARTWEBPREM_R02_TOKEN_27' => token, 'CHARTWEBPREM_R10_TOKEN_27' => token }
    prior = ENV.to_h.slice(*config.keys)
    ENV.update(config)
    example.run
  ensure
    config.each_key { |k| ENV[k] = prior[k] }
  end

  def play
    bytes = +''.b
    provider.stream(session, request_id) { |chunk| bytes << chunk }
    bytes
  end

  def recognize
    provider.recognize(session, audio, 'audio/ogg', request_id)
  end

  def reply(data)
    stub_request(:post, commands).to_return(headers: { 'Content-Type' => 'application/json' }, body: JSON.generate(data))
  end

  it 'streams the signed-in tenant’s exact L16 samples for a multilingual request' do
    pcm = [0, 32_767, -32_768].pack('s>*')
    message = stub_request(:post, tts).with(headers: { 'Authorization' => "Bearer #{token}", 'Idempotency-Key' => request_id }) do |request|
      JSON.parse(request.body).slice('tenant_id', 'locale', 'text', 'contract') ==
        { 'tenant_id' => 27, 'locale' => 'hi-IN', 'text' => 'नमस्ते', 'contract' => described_class::TTS }
    end
    message.to_return(body: pcm, headers: { 'Content-Type' => described_class::PCM })
    expect(play).to eq(pcm)
  end

  it 'rejects a partial PCM sample' do
    stub_request(:post, tts).to_return(body: 'abc', headers: { 'Content-Type' => described_class::PCM })
    expect { play }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
  end

  it 'does not follow provider redirects or disclose the bearer token to a second host' do
    stub_request(:post, tts).to_return(status: 302, headers: { 'Location' => 'https://other.example.test/' })
    expect { play }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
  end

  it 'fails closed without tenant credentials' do
    ENV.delete('CHARTWEBPREM_R02_TOKEN_27')
    expect { play }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
    expect(a_request(:post, tts)).not_to have_been_made
  end

  it 'rejects cleartext transport before dispatch' do
    ENV['CHARTWEBPREM_R02_URL'] = 'http://r02.example.test/speech'
    expect { play }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
  end

  it 'validates a Silero-segmented intent for this session' do
    reply(receipt)
    expect(recognize).to eq('stop')
  end

  it 'refuses unrelated tenants and stale request IDs' do
    reply(receipt.merge(tenant_id: 28))
    expect { recognize }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
    reply(receipt.merge(request_id: 'old'))
    expect { recognize }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
  end

  it 'rejects commands outside the allowlist and low confidence results' do
    reply(receipt.merge(intent: 'send'))
    expect { recognize }.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
    reply(receipt.merge(confidence: 0.2))
    expect { recognize }.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
  end

  it 'rejects non-Opus input before contacting R10' do
    expect { provider.recognize(session, Base64.strict_encode64('not audio at all'), 'audio/ogg', request_id) }
      .to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
    expect(a_request(:post, commands)).not_to have_been_made
  end
end
