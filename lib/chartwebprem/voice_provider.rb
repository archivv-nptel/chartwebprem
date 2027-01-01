# frozen_string_literal: true

require 'net/http'

# The only network boundary for voice. Endpoints and credentials are supplied by the operator.
class Chartwebprem::VoiceProvider
  include Chartwebprem::RuntimePrimitives

  TTS = 'contracts.audio.tts.http.v1'
  COMMAND = 'contracts.audio.command.http.v1'
  INTENTS = %w[play stop delete].freeze
  TYPES = { 'audio/ogg' => 'OggS'.b, 'audio/webm' => "\x1a\x45\xdf\xa3".b }.freeze
  PCM = 'audio/L16;rate=24000;channels=1'
  MAX_AUDIO = 24_000 * 2 * 60

  def initialize(tenant)
    @tenant = tenant
  end

  def stream(session, request_id, &)
    data = { contract: TTS, session_id: session.fetch(:id), locale: session.fetch(:locale),
             text: session.fetch(:text), codec: 'pcm16', sample_rate: 24_000 }
    post('R02', data, request_id, PCM) do |response|
      validate_pcm(response)
      read_bounded(response, MAX_AUDIO, &)
    end
  end

  def recognize(session, audio, mime, request_id)
    validate_audio(audio, mime)
    data = { contract: COMMAND, session_id: session.fetch(:id), locale: session.fetch(:locale),
             vad: 'silero', mime: mime, audio: audio, intents: INTENTS }
    result = +''
    post('R10', data, request_id, 'application/json') do |response|
      raise CircuitOpenError unless response.content_type == 'application/json'

      read_bounded(response, 4096) { |chunk| result << chunk }
    end
    intent(JSON.parse(result), session.fetch(:id), request_id)
  rescue JSON::ParserError
    raise CircuitOpenError
  end

  private

  def validate_audio(audio, mime)
    raise ValidationError unless TYPES.key?(mime) && audio.is_a?(String) && audio.bytesize.between?(16, 240_000)

    content = Base64.strict_decode64(audio)
    raise ValidationError unless content.start_with?(TYPES.fetch(mime)) && content.byteslice(0, 4096).include?('OpusHead')
  rescue ArgumentError
    raise ValidationError
  end

  def intent(record, session_id, request_id)
    expected = { 'contract' => COMMAND, 'tenant_id' => @tenant, 'session_id' => session_id, 'request_id' => request_id, 'vad' => 'silero' }
    raise CircuitOpenError unless record.is_a?(Hash) && record.slice(*expected.keys) == expected
    raise CircuitOpenError unless record.keys.sort == (expected.keys + %w[intent confidence]).sort
    raise ValidationError unless INTENTS.include?(record['intent']) && record['confidence'].is_a?(Numeric) && record['confidence'].between?(0.85, 1)

    record['intent']
  end

  def validate_pcm(response)
    raise CircuitOpenError unless response.content_type.to_s.casecmp?('audio/L16')
    raise CircuitOpenError unless response.type_params.values_at('rate', 'channels') == %w[24000 1]
  end

  def read_bounded(response, limit)
    size = 0
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 65
    response.read_body do |chunk|
      next if chunk.empty?

      size += chunk.bytesize
      raise CircuitOpenError if size > limit || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      yield chunk
    end
    validate_size(response, limit, size)
  end

  def validate_size(response, limit, size)
    raise CircuitOpenError if size.zero? || (response.content_length && response.content_length != size)
    raise CircuitOpenError if limit == MAX_AUDIO && size.odd?
  end

  def endpoint(provider)
    url = URI.parse(ENV.fetch("CHARTWEBPREM_#{provider}_URL", ''))
    raise CircuitOpenError unless url.is_a?(URI::HTTPS) && url.host.present? && !url.userinfo && !url.fragment && !url.query

    url
  rescue URI::InvalidURIError
    raise CircuitOpenError
  end

  def post(provider, data, request_id, accept, &)
    raise CircuitOpenError unless ENV['CHARTWEBPREM_VOICE_ENABLED'] == 'true'

    url = endpoint(provider)
    token = ENV.fetch("CHARTWEBPREM_#{provider}_TOKEN_#{@tenant}", '')
    raise CircuitOpenError unless token.match?(/\A[!-~]{32,512}\z/)

    request = Net::HTTP::Post.new(url, 'Accept' => accept, 'Content-Type' => 'application/json', 'Accept-Encoding' => 'identity')
    request['Authorization'] = "Bearer #{token}"
    request['Idempotency-Key'] = request_id
    request.body = JSON.generate(data.merge(tenant_id: @tenant, request_id: request_id))
    perform(url, request, &)
  end

  def perform(url, request)
    Net::HTTP.start(url.host, url.port, use_ssl: true, verify_mode: OpenSSL::SSL::VERIFY_PEER,
                                        open_timeout: 2, read_timeout: 5, write_timeout: 3, max_retries: 0) do |http|
      http.request(request) do |response|
        raise CircuitOpenError unless response.code == '200'

        yield response
      end
    end
  rescue Timeout::Error, IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError
    raise CircuitOpenError
  end
end
