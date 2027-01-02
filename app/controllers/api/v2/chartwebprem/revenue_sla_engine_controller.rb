class Api::V2::Chartwebprem::RevenueSlaEngineController < Api::V2::Chartwebprem::TicketOperationsController
  OPERATION = ::Chartwebprem::Batch11::F51RevenueSlaEngine

  def snapshots
    return head :forbidden unless authenticate_by_access_token? && publisher?

    body = snapshot_body
    row, status = Current.account.with_lock { publish_snapshot(body) }
    render json: { id: row.id, observed_at: row.updated_at.utc.iso8601(6) }, status: status
  end

  private

  def publish_snapshot(body)
    account = Current.account
    raise Pundit::NotAuthorizedError unless account.account_users.lock.find(Current.account_user.id).administrator?

    config = active_configuration(account, body['expected_version'])
    external = mapped_company(config.payload, body)
    Company.where(account_id: account.id).find(body['company_id'])
    ::Chartwebprem::RevenueSnapshot.new(account.id, external).publish!(body)
  end

  def mapped_company(payload, body)
    bindings = payload['companies'] if payload.is_a?(Hash) && payload.keys == ['companies']
    raise ::Chartwebprem::RuntimePrimitives::ValidationError unless bindings.is_a?(Hash) && bindings.size.between?(1, 200)

    external = bindings[body['company_id'].to_s]
    raise ActiveRecord::RecordNotFound unless external.present? && external == body['account_external_id']

    external
  end

  def publisher?
    configured = ENV.fetch('CHARTWEBPREM_R26_PUBLISHER_ID', '')
    configured.present? && configured == Current.account_user.user_id.to_s
  end

  def snapshot_body
    body = request.request_parameters
    valid = request.media_type == 'application/json' && request.raw_post.bytesize <= 1.kilobyte &&
            body.keys.sort == %w[account_external_id arr_tier company_id days_to_renewal expected_version observed_at] &&
            %w[company_id expected_version].all? { |key| body[key].is_a?(Integer) && body[key].positive? }
    raise ::Chartwebprem::RuntimePrimitives::ValidationError unless valid

    body
  end
end
