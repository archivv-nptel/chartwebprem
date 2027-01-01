# frozen_string_literal: true

require 'net/http'

# Raw bytes may only go to the quarantine endpoint. Extraction sees a clean reference.
class Chartwebprem::OcrPipeline
  include Chartwebprem::RuntimePrimitives

  CONTRACT = 'contracts.pdf.ops.http.v1'
  MAX_BYTES = 5.megabytes
  SIGNATURES = { 'application/pdf' => '%PDF-'.b, 'image/png' => "\x89PNG\r\n\x1a\n".b, 'image/jpeg' => "\xff\xd8\xff".b }.freeze
  THRESHOLDS = [0.90, 0.80, 0.70, 0].freeze
  ENGINES = %w[tesseract_fast surya_layout paddle_ocr minicpm_v_vision].freeze

  def initialize(tenant)
    @tenant = tenant
  end

  def extract(blob, delivery)
    raise CircuitOpenError unless ENV['CHARTWEBPREM_OCR_ENABLED'] == 'true'

    bytes = read_blob(blob)
    binding = { 'contract' => CONTRACT, 'tenant_id' => @tenant, 'sha256' => Digest::SHA256.hexdigest(bytes) }
    ref = quarantine(binding, blob.content_type, bytes, delivery)
    yield
    recognize(binding.merge('reference' => ref), delivery)
  end

  private

  def read_blob(blob)
    magic = SIGNATURES[blob.content_type]
    raise ValidationError unless magic && blob.byte_size.between?(1, MAX_BYTES)

    bytes = +''.b
    blob.download do |chunk|
      raise ValidationError if bytes.bytesize + chunk.bytesize > MAX_BYTES

      bytes << chunk
    end
    raise ValidationError unless bytes.bytesize == blob.byte_size && bytes.start_with?(magic)

    bytes
  rescue ActiveStorage::FileNotFoundError
    raise NotFoundError
  end

  def quarantine(binding, type, bytes, delivery)
    input = binding.merge('content_type' => type, 'content' => Base64.strict_encode64(bytes), 'max_pages' => 25, 'max_pixels' => 25_000_000)
    receipt = call('R43', input, "#{delivery}-scan", 4096)
    check_binding(receipt, binding)
    raise ValidationError unless receipt['verdict'] == 'clean'
    raise ValidationError unless receipt['pages'].is_a?(Integer) && receipt['pages'].between?(1, 25)

    ref = receipt['reference']
    raise CircuitOpenError unless ref.is_a?(String) && ref.match?(/\A[a-zA-Z0-9_-]{8,128}\z/)

    ref
  end

  def recognize(binding, delivery)
    ENGINES.each_with_index do |engine, index|
      input = binding.merge('engine' => engine)
      data = call('R34', input, "#{delivery}-#{index}", 512.kilobytes)
      check_binding(data, input)
      score = data['confidence']
      raise CircuitOpenError unless score.is_a?(Numeric) && score.between?(0, 1)

      return normalize(data) if score >= THRESHOLDS.fetch(index)
    end
  end

  def check_binding(data, binding)
    raise CircuitOpenError unless data.is_a?(Hash) && data.slice(*binding.keys) == binding
  end

  def bounded?(items, limit)
    items.is_a?(Array) && items.length <= limit
  end

  def normalize(data)
    words = data['words']
    rows = data['rows']
    raise CircuitOpenError unless bounded?(words, 3000) && bounded?(rows, 150)
    raise CircuitOpenError if words.empty? && rows.empty?

    { engine: data['engine'], confidence: data['confidence'], words: words.map { |word| normalize_word(word) }, markdown: markdown(rows) }
  end

  def normalize_word(word)
    raise CircuitOpenError unless word.is_a?(Hash) && word['page'].is_a?(Integer) && word['page'].between?(1, 25)

    { text: clean(word['text']), bbox: coordinates(word['bbox']), page: word['page'] }
  end

  def fraction?(value)
    value.is_a?(Numeric) && value.between?(0, 1)
  end

  def coordinates(bounds)
    raise CircuitOpenError unless bounds.is_a?(Array) && bounds.size == 4 && bounds.all? { |v| fraction?(v) }
    raise CircuitOpenError unless bounds[0] < bounds[2] && bounds[1] < bounds[3]

    bounds
  end

  def clean(text)
    raise CircuitOpenError unless text.is_a?(String) && text.bytesize <= 1024 && text.exclude?("\0")

    text.gsub(/[[:space:]]+/, ' ').strip
  end

  def column_count(row)
    row.is_a?(Array) ? row.size : 0
  end

  def markdown(rows)
    return '' if rows.empty?

    width = column_count(rows.first)
    raise CircuitOpenError unless width.between?(1, 32)

    lines = rows.map do |row|
      raise CircuitOpenError unless column_count(row) == width

      cells = row.map { |cell| clean(cell).gsub('|') { '\|' } }
      "| #{cells.join(' | ')} |"
    end
    lines.insert(1, "| #{Array.new(width, '---').join(' | ')} |").join("\n")
  end

  def call(service, data, key, limit)
    url = URI.parse(ENV.fetch("CHARTWEBPREM_#{service}_URL", ''))
    token = ENV.fetch("CHARTWEBPREM_#{service}_TOKEN_#{@tenant}", '')
    raise CircuitOpenError unless token.match?(/\A[!-~]{32,512}\z/) && trusted?(url)

    request = Net::HTTP::Post.new(url, 'Authorization' => "Bearer #{token}", 'Idempotency-Key' => key, 'Content-Type' => 'application/json')
    request.body = JSON.generate(data)
    transmit(url, request, limit)
  rescue URI::InvalidURIError, JSON::ParserError, Timeout::Error, IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse
    raise CircuitOpenError
  end

  def trusted?(url)
    url.is_a?(URI::HTTPS) && url.host.present? && !url.userinfo && !url.fragment && !url.query
  end

  def transmit(url, request, limit)
    body = +''.b
    Net::HTTP.start(url.host, url.port, use_ssl: true, verify_mode: OpenSSL::SSL::VERIFY_PEER,
                                        open_timeout: 2, read_timeout: 6, write_timeout: 4, max_retries: 0) do |client|
      client.request(request) do |response|
        raise CircuitOpenError unless response.code == '200' && response.content_type == 'application/json'

        response.read_body do |chunk|
          raise CircuitOpenError if body.bytesize + chunk.bytesize > limit

          body << chunk
        end
      end
    end
    JSON.parse(body)
  end
end
