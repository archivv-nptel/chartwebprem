class Api::V2::Chartwebprem::AiRouterDlpController < Api::V2::Chartwebprem::OperationsController
  ROUTER = ::Chartwebprem::Batch2::F10AiRouterDlp
  FEATURE = ROUTER::FEATURE_ID
  PROVIDER = ::Chartwebprem::RoutingProvider
  REQUEST = ::Chartwebprem::RoutingRequest
  CATALOG = ::Chartwebprem::RouterCatalog

  rescue_from PROVIDER::Unavailable, CATALOG::Unavailable, CircuitOpenError do
    response.set_header('Retry-After', '5')
    failure('OWN04_PROVIDER_UNAVAILABLE', :service_unavailable, true)
  end
  rescue_from PROVIDER::Rejected, REQUEST::Exhausted do
    failure('OWN04_PROVIDER_REJECTED', :bad_gateway, false)
  end

  def index
    policies = service.list_route_policies(tenant_id: Current.account.id)
    render json: catalog.details.merge(policies: policies.map { |row| policy_view(row) })
  end

  def show
    render json: policy_view(service.get_route_policy(tenant_id: Current.account.id, id: record_id))
  end

  def create
    row = service.create_route_policy(**principal, **catalog.policy(@data), idempotency_key: key)
    render_created(policy_view(row.fetch(:record)))
  end

  def update
    expected = version
    row = service.update_route_policy(**principal, **catalog.policy(@data), id: record_id, expected_version: expected)
    render json: policy_view(row.fetch(:record))
  end

  def destroy
    service.get_route_policy(tenant_id: Current.account.id, id: record_id)
    remove
  end

  def complete
    expected = version
    prompt = validate_text(fields(%w[prompt], %w[prompt]).fetch('prompt'), 16_384)
    result = REQUEST.new(repository, principal).call(id: record_id, version: expected, key: key, prompt: prompt)
    render_created(result)
  end

  private

  def policy_view(row)
    row.slice(:id, :version, :payload, :replayed)
  end

  def catalog
    @catalog ||= CATALOG.new(Current.account.id)
  end

  def service
    @service ||= ROUTER.new(repo: repository)
  end

  def failure(code, status, retryable)
    render json: { code: code, retryable: retryable, degraded_fallback_used: true, fallback: 'manual', correlation_id: request.request_id },
           status: status
  end
end
