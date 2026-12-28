class Api::V2::Chartwebprem::CrmSidebarController < Api::V2::Chartwebprem::OperationsController
  FEATURE = 'R21-F05'.freeze

  rescue_from ForbiddenError do
    head :forbidden
  end
  rescue_from ActiveRecord::RecordNotFound do
    head :not_found
  end

  def index
    render json: service.list_profiles(tenant_id: principal[:tenant_id])
  end

  def ticket
    raise ValidationError if @data.any?

    render json: { ticket: ::Chartwebprem::OperationTicket.issue(FEATURE, Current.account_user), expires_in: 300 }
  end

  def show
    render json: service.get_profile(tenant_id: principal[:tenant_id], id: record_id)
  end

  def create
    attrs = fields(%w[company_id rules fields], %w[company_id rules])
    id = attrs.delete('company_id')
    raise ValidationError unless id.is_a?(Integer) && id.between?(1, (2**63) - 1)

    company = Company.where(account_id: Current.account.id).find(id)
    Current.account.with_lock do
      render_created(service.create_profile(**principal, **validated(attrs), account_ref: "company:#{company.id}", idempotency_key: key))
    end
  end

  def update
    expected = version
    attrs = validated(fields(%w[fields rules]))
    render json: service.update_profile(**principal, **attrs, id: record_id, expected_version: expected)
  end

  def check
    facts = fields(%w[context], %w[context]).fetch('context')
    raise ValidationError unless facts.is_a?(Hash)

    render json: service.evaluate_rules(**principal, id: record_id, context: facts)
  end

  def audit
    result = service.verify_audit_chain(tenant_id: principal[:tenant_id])
    render json: result, status: result[:valid] ? :ok : :conflict
  end

  def publish
    raise ForbiddenError unless Current.account_user.user_id.to_s == ENV['CHARTWEBPREM_R26_PUBLISHER_ID']

    render_created(feed.publish(request.raw_post, request.headers['X-R26-Signature'], key))
  end

  def context
    display = request.path_parameters.fetch(:display)
    raise NotFoundError unless display.match?(/\A[1-9]\d{0,9}\z/)

    conversation = Current.account.conversations.find_by!(display_id: display)
    authorize conversation, :show?
    render json: feed.read(conversation)
  end

  def destroy
    service.get_profile(tenant_id: principal[:tenant_id], id: record_id)
    remove
  end

  private

  def validated(attrs)
    values = attrs.fetch('fields', {})
    raise ValidationError unless values.is_a?(Hash) && values.size <= 64

    values.each do |name, value|
      raise ValidationError unless name.match?(/\A[a-z][a-z0-9_]{0,47}\z/)

      validate_text(value)
    end
    attrs.symbolize_keys
  end

  def service
    @service ||= ::Chartwebprem::Batch1::F05CrmSidebar.new(repo: repository)
  end

  def feed
    ::Chartwebprem::CrmContext.new(Current.account_user, repository)
  end
end
