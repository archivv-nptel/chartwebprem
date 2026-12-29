class Chartwebprem::McpProvider
  class RpcError < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super('R38 refused the invocation')
    end
  end

  TRANSPORT = Chartwebprem::ContractTransport

  def initialize
    @client = TRANSPORT.new('MCP_R38')
  end

  def destination
    Digest::SHA256.hexdigest(@client.endpoint.to_s)
  end

  def invoke(row, token, arguments)
    data = row.fetch(:payload)
    params = { name: data.fetch('name'), arguments: arguments, _meta: { version: data.fetch('version') } }
    body = { jsonrpc: '2.0', id: row[:id], method: 'tools/call', params: params }
    headers = { 'Authorization' => "Bearer #{token}", 'Idempotency-Key' => row[:id],
                'X-Contract-Version' => Chartwebprem::Batch3::F12McpGateway::CONTRACT_VERSION }
    result = @client.post(body.to_json, headers, destination: data.fetch('destination'))
    extract(result, row[:id])
  end

  private

  def extract(response, id)
    raise TRANSPORT::Rejected unless response.is_a?(Hash) && response['jsonrpc'] == '2.0' && response['id'] == id
    raise RpcError, error_code(response['error']) if response.keys.sort == %w[error id jsonrpc]
    raise TRANSPORT::Rejected unless response.keys.sort == %w[id jsonrpc result] && response['result'].is_a?(Hash)

    content(response.fetch('result'))
  end

  def content(result)
    raise RpcError, -32_001 if result['isError'] == true
    raise TRANSPORT::Rejected unless result.fetch('isError', false) == false

    result.fetch('structuredContent') { raise TRANSPORT::Rejected }
  end

  def error_code(error)
    raise TRANSPORT::Rejected unless error.is_a?(Hash) && error['code'].is_a?(Integer) && error['message'].is_a?(String)

    error['code']
  end
end
