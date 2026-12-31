require 'net/http'

class Chartwebprem::PdfRenderer
  include Chartwebprem::RuntimePrimitives
  CONTRACT = 'contracts.pdf.render.http.v1'.freeze
  LIMIT = 2.megabytes
  BRAND = /\A#[a-fA-F0-9]{6}\z/

  def html(report, brand)
    raise ValidationError unless brand.is_a?(String) && brand.match?(BRAND)

    rows = report.fetch('counts').sort.map do |status, count|
      "<tr><th>#{ERB::Util.html_escape(status)}</th><td>#{Integer(count)}</td></tr>"
    end.join
    dates = %w[from until].map { |key| Time.iso8601(report.fetch(key)).utc.to_date.iso8601 }
    %(<html lang="en"><head><meta charset="utf-8"><style>h1{color:#{brand.downcase}}td,th{padding:8px}</style></head>) +
      %(<body><h1>Conversation status</h1><p>#{dates.join(' to ')} UTC</p><table>#{rows}</table></body></html>)
  end

  def render(row)
    target = endpoint
    raw = body(row)
    message = request(target, raw, row)
    result = nil
    Net::HTTP.start(target.host, target.port, use_ssl: true, open_timeout: 2, read_timeout: 8, write_timeout: 3) do |http|
      http.request(message) { |response| result = pdf(response) }
    end
    result
  rescue KeyError, URI::InvalidURIError, SocketError, IOError, Timeout::Error, SystemCallError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse
    raise CircuitOpenError
  end

  private

  def body(row)
    data = row.payload
    { contract: CONTRACT, tenant_id: row.tenant_id, snapshot: data.fetch('digest'), format: 'pdf_a4',
      html: html(data.fetch('report'), data.fetch('brand')) }.to_json
  end

  def endpoint
    uri = URI.parse(ENV.fetch('CHARTWEBPREM_R01_URL'))
    raise CircuitOpenError unless uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.userinfo && !uri.query && !uri.fragment

    uri
  end

  def request(uri, raw, row)
    secret = ENV.fetch('CHARTWEBPREM_R01_SECRET')
    raise CircuitOpenError if secret.strip.bytesize < 32

    sent = Time.current.to_i.to_s
    delivery = "r21-#{row.tenant_id}-#{row.id}"
    message = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/json', 'Accept' => 'application/pdf', 'Idempotency-Key' => delivery)
    message['X-R21-Timestamp'] = sent
    message['X-R21-Signature'] = Chartwebprem::RuntimePrimitives.hmac_sha256(secret, "#{sent}.#{delivery}.#{raw}")
    message.body = raw
    message
  end

  def pdf(response)
    raise CircuitOpenError unless response.code == '200' && response.content_type == 'application/pdf'

    bytes = ''.b
    response.read_body do |chunk|
      raise CircuitOpenError if bytes.bytesize + chunk.bytesize > LIMIT

      bytes << chunk.b
    end
    raise CircuitOpenError unless bytes.start_with?('%PDF-') && bytes.rstrip.end_with?('%%EOF')

    bytes
  end
end
