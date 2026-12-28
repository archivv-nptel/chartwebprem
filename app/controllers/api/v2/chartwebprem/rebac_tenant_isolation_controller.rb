class Api::V2::Chartwebprem::RebacTenantIsolationController < Api::V2::Chartwebprem::OperationsController
  SERVICE = ::Chartwebprem::Batch2::F09RebacTenantIsolation
  FEATURE = SERVICE::FEATURE_ID

  def index
    rows = service.list_policies(tenant_id: Current.account.id, limit: 100)
    render json: { policies: rows, enforced: ::Chartwebprem::RelationshipGuard.enabled?(Current.account) }
  end

  def show
    render json: service.get_policy(tenant_id: Current.account.id, id: record_id)
  end

  def create
    row = service.create_policy(**principal, **tuple, idempotency_key: key)
    render_created(row.fetch(:record))
  end

  def update
    expected = version
    row = service.update_policy(**principal, id: record_id, expected_version: expected, **tuple)
    render json: row.fetch(:record)
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.delete_policy(tenant_id: Current.account.id, id: record_id, expected_version: expected)
    head :no_content
  end

  def check
    requested = @data.delete('requested_tenant_id') { Current.account.id.to_s }
    validate_text(requested, 32)
    result = service.check_permission(tenant_id: Current.account.id, requested_tenant_id: requested, **tuple)
    render json: result.merge(preview: true), status: result[:incident_id] ? :forbidden : :ok
  end

  def invalidate
    raise ForbiddenError unless ::Chartwebprem::RelationshipInvalidationJob.publisher?(principal[:actor_id])

    token = validate_text(fields(%w[zed_token], %w[zed_token]).fetch('zed_token'), 1024)
    raise ValidationError unless ::Chartwebprem::AuthzedClient::TOKEN.match?(token)

    row = ::Chartwebprem::RelationshipInvalidationJob.record(repository, principal, token, key)
    render_created(row.slice(:id, :version, :replayed))
  end

  def replay
    raise ValidationError if @data.any?

    count = ::Chartwebprem::RelationshipInvalidationJob.enqueue_pending(Current.account.id)
    render json: service.replay_outbox(tenant_id: Current.account.id).merge(invalidations_enqueued: count)
  end

  private

  def service
    @service ||= SERVICE.new(repo: repository, actor_id: principal.fetch(:actor_id))
  end

  def tuple
    fields(SERVICE::FIELDS, SERVICE::FIELDS).symbolize_keys
  end
end
