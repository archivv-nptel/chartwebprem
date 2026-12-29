class Api::V2::Chartwebprem::McpGatewayController < Api::V2::Chartwebprem::OperationsController
  SERVICE = ::Chartwebprem::Batch3::F12McpGateway
  FEATURE = SERVICE::FEATURE_ID

  rescue_from ::Chartwebprem::McpCapability::Denied do
    rpc_error(-32_003, 'Capability denied', :forbidden)
  end

  rescue_from ::Chartwebprem::ContractTransport::Unavailable, ::Chartwebprem::McpCatalog::Unavailable, CircuitOpenError do
    rpc_error(-32_004, 'Execution unavailable. Retry with the same key.', :service_unavailable)
  end

  rescue_from ::Chartwebprem::McpProvider::RpcError do |error|
    rpc_error(error.code, 'Tool call failed', :bad_gateway)
  end

  def index
    render json: { tools: gateway.tools, invocations: gateway.list_invocations }
  end

  def show
    render json: gateway.review(record_id, token)
  end

  def decide
    expected = version
    action = fields(%w[decision], %w[decision]).fetch('decision')
    render json: gateway.decide(record_id, expected, action, token)
  end

  def rpc
    return rpc_error(-32_600, 'Invalid Request', :bad_request) unless valid_request?

    @request_id = @data['id']
    result = dispatch_rpc
    render json: { jsonrpc: '2.0', id: @request_id, result: result } unless performed?
  rescue ValidationError, NotFoundError
    rpc_error(-32_602, 'Invalid params', :bad_request)
  rescue ConflictError
    rpc_error(-32_005, 'Version, key or execution conflict', :conflict)
  end

  private

  def valid_request?
    id = @data['id']
    return false unless id.is_a?(Integer) || (id.is_a?(String) && id.bytesize.between?(1, 128))

    @data.keys.sort == %w[id jsonrpc method params] && @data['jsonrpc'] == '2.0' && @data['method'].is_a?(String)
  end

  def dispatch_rpc
    case @data['method']
    when 'tools/list'
      raise ValidationError unless @data['params'] == {}

      { tools: gateway.tools }
    when 'tools/call' then gateway.invoke(@data['params'], key, token)
    else rpc_error(-32_601, 'Method not found', :bad_request)
    end
  end

  def rpc_error(code, message, status)
    render json: { jsonrpc: '2.0', id: @request_id, error: { code: code, message: message } }, status: status
  end

  def token
    request.headers['X-R22-Capability']
  end

  def gateway
    @gateway ||= SERVICE.new(repo: repository, **principal)
  end
end
