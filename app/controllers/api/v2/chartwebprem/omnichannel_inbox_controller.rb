class Api::V2::Chartwebprem::OmnichannelInboxController < Api::V2::Chartwebprem::OperationsController
  FEATURE = 'R21-F02'.freeze
  INPUTS = %w[channel body sender thread_id expected_sha256].freeze

  def ticket
    raise ValidationError if @data.any?

    render json: { ticket: ::Chartwebprem::OperationTicket.issue(FEATURE, Current.account_user), expires_in: 300 }
  end

  def index
    render json: { incoming: inbox.recent, messages: service.list_messages(tenant_id: principal[:tenant_id]) }
  end

  def handoff
    attrs = fields(%w[message_id checksum], %w[message_id checksum])
    id = attrs['message_id']
    raise ValidationError unless id.is_a?(Integer) && id.positive?

    result = inbox.handoff(id, validate_text(attrs['checksum'], 64), key) { |ticket| authorize ticket, :show? }
    render_created(result)
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def show
    render json: service.get_message(tenant_id: principal[:tenant_id], id: record_id)
  end

  def create
    attrs = validated(fields(INPUTS, %w[channel body expected_sha256]))
    result = service.create_message(**principal, **attrs, idempotency_key: key)
    render_created(result.fetch(:record))
  end

  def update
    expected = version
    attrs = validated(fields(%w[body expected_sha256], %w[body expected_sha256]))
    render json: service.update_message(**principal, **attrs, id: record_id, expected_version: expected).fetch(:record)
  end

  def destroy
    service.get_message(tenant_id: principal[:tenant_id], id: record_id)
    remove
  end

  private

  def inbox
    ::Chartwebprem::InboxMessages.new(Current.account, Current.account_user.user, repository)
  end

  def service
    @service ||= ::Chartwebprem::Batch1::F02OmnichannelInbox.new(repo: repository)
  end

  def validated(values)
    values.each { |name, value| validate_text(value, name == 'body' ? 131_072 : 255) }
    raise ValidationError unless values['expected_sha256'].match?(/\A[0-9a-f]{64}\z/i)

    values.symbolize_keys
  end
end
