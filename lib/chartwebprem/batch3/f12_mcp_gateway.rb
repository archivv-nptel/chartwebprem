class Chartwebprem::Batch3::F12McpGateway
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F12'.freeze
  ENTITY_KEY = 'chartwebprem_mcp_tool_invocations_f12'.freeze
  EVENT_TYPE = 'com.meridian.r21.typed_mcp_server_tool_schema_contract.v1'.freeze
  CONTRACT_VERSION = 'contracts.mcp.gateway.v1'.freeze
  TRANSPORT = Chartwebprem::ContractTransport

  def initialize(repo:, tenant_id:, actor_id:)
    @tenant = tenant_id.to_s
    @repo = repo
    @actor = actor_id
    @catalog = Chartwebprem::McpCatalog.new(@tenant)
    @permissions = Chartwebprem::McpCapability.new(@tenant, actor_id)
    @records = Chartwebprem::McpInvocations.new(repo, @tenant, actor_id)
    @provider = Chartwebprem::McpProvider.new
  end

  def tools
    @catalog.list
  end

  def list_invocations
    @records.list
  end

  def review(id, token)
    @permissions.authorize!(token, 'review', id)
    @records.show(id)
  end

  def decide(id, version, action, token)
    raise ValidationError unless %w[approved rejected].include?(action)

    @permissions.authorize!(token, action, id)
    @records.decide(id, version, action)
  end

  def invoke(params, key, token)
    raise ValidationError unless params.is_a?(Hash) && params.keys.sort == %w[arguments name version]

    spec = @catalog.fetch(params['name'], params['version'])
    authorize!(token, spec)
    @catalog.validate!(spec, params['arguments'])
    row = @records.reserve(key, spec, params['arguments'], @provider.destination)
    case row.dig(:payload, 'phase')
    when 'pending_approval', 'rejected' then envelope(row)
    when 'executed' then envelope(row, @records.open_data(row, 'output'))
    when 'failed' then raise Chartwebprem::McpProvider::RpcError, row.dig(:payload, 'code')
    else execute(row, spec, token)
    end
  end

  private

  def authorize!(token, spec)
    @repo.check_actor!(@tenant, @actor)
    @permissions.authorize!(token, 'invoke', "#{spec['name']}@#{spec['version']}")
  end

  def execute(row, spec, token)
    raise CircuitOpenError if Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@tenant)

    claimed = @records.claim(row)
    authorize!(token, spec)
    result = @provider.invoke(claimed, token, @records.open_data(claimed, 'input'))
    @catalog.output!(spec, result)
    authorize!(token, spec)
    envelope(@records.complete(claimed, result), result)
  rescue Chartwebprem::McpProvider::RpcError => e
    @records.fail_call(claimed, e.code)
    raise
  rescue TRANSPORT::Rejected, Chartwebprem::McpCatalog::BadOutput
    @records.fail_call(claimed, -32_002)
    raise Chartwebprem::McpProvider::RpcError, -32_002
  end

  def envelope(row, result = nil)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/mcp-gateway', subject: row[:id],
                                                        tenant_id: @tenant, data: row[:payload].slice('name', 'phase', 'version'))
    event['id'] = "#{row[:id]}-#{row[:version]}"
    event['time'] = row[:updated_at].utc.iso8601
    { invocation: @records.summary(row), structuredContent: result, event: event, contract: CONTRACT_VERSION }
  end
end
