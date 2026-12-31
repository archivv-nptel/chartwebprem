class Api::V2::Chartwebprem::BillingEntitlementsController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch4::F20BillingEntitlements::FEATURE_ID

  def show
    render json: service.overview
  end

  def portal
    raise ValidationError unless @data.empty?

    render json: service.portal(key)
  end

  def stream
    entries = service.stream(request.headers['Last-Event-ID'].presence || '0')
    response.set_header('X-Accel-Buffering', 'no')
    response.content_type = 'text/event-stream'
    self.response_body = entries.presence || [": caught up\n\n"]
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_billing(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
