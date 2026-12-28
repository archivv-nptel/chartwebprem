class Api::V2::Chartwebprem::KbDeflectionController < Api::V2::Chartwebprem::OperationsController
  after_action :notify_changes, only: %i[create update destroy delta compact]

  FEATURE = 'R21-F03'.freeze
  CONTENT = %w[title body tags rules].freeze

  def ticket
    raise ValidationError if @data.any?

    render json: { ticket: ::Chartwebprem::OperationTicket.issue(FEATURE, Current.account_user), expires_in: 300 }
  end

  def index
    render json: service.list_articles(tenant_id: principal[:tenant_id])
  end

  def show
    render json: service.get_article(tenant_id: principal[:tenant_id], id: record_id)
  end

  def create
    attrs = content(fields(CONTENT, %w[title body]))
    render_created(service.create_article(**principal, **attrs, idempotency_key: key).fetch(:article))
  end

  def update
    expected = version
    attrs = content(fields(CONTENT))
    render json: service.update_article(**principal, id: record_id, expected_version: expected, **attrs).fetch(:article)
  end

  def delta
    expected = version
    attrs = fields(CONTENT + %w[lamport_clock vector_clock delta_id], %w[title body tags rules lamport_clock vector_clock delta_id])
    content(attrs.slice(*CONTENT))
    validate_clock(attrs)
    render json: service.reconcile_delta(**principal, id: record_id, expected_version: expected, delta: attrs)
  end

  def compact
    expected = version
    raise ValidationError if @data.any?

    render json: service.compact_snapshot(**principal, id: record_id, expected_version: expected)
  end

  def deflect
    portal = @data.delete('portal_id')
    raise ValidationError unless portal.is_a?(Integer) && portal.positive?

    context = ::Chartwebprem::PublishedContext.new(Current.account, portal)
    decision = service.deflect_query(**principal, **query_fields) { |articles| context.eligible(articles) }
    source = context.references[decision[:article_id]]
    render json: decision.merge(source: source)
  end

  def preview
    result = service.deflect_query(**principal, **query_fields)
    render json: result.except(:event).merge(decision: 'admin_preview', preview: true)
  end

  def destroy
    remove
  end

  private

  def query_fields
    attrs = fields(%w[query min_confidence], %w[query])
    validate_text(attrs['query'], 1024)
    confidence = attrs.fetch('min_confidence', 1)
    raise ValidationError unless confidence.is_a?(Numeric) && confidence.between?(0, 1)

    attrs.symbolize_keys
  end

  def notify_changes
    return unless response.successful? && (action_name != 'create' || response.status == 201)

    tenant = Current.account.id
    row = Chartwebprem::AuditChainEntry.where(tenant_id: tenant, feature_id: "operations.#{FEATURE}").order(sequence: :desc).first
    return unless row

    change = { schema_version: 1, event: ::Chartwebprem::Batch1::F03KbDeflection::EVENT_TYPE, sequence: row.sequence,
               account_id: tenant, checksum: row.entry_hash }
    ActiveRecord.after_all_transactions_commit do
      ActionCable.server.broadcast(KnowledgeChangesChannel.stream_name(tenant), change)
    end
  end

  def validate_clock(attrs)
    validate_text(attrs['delta_id'], 128)
    vc = attrs['vector_clock']
    raise ValidationError unless vc.is_a?(Hash) && vc.size.between?(1, 64)

    vc.each_key { |node| validate_text(node, 64) }
    raise ValidationError unless (vc.values + [attrs['lamport_clock']]).all? { |v| v.is_a?(Integer) && v.between?(1, (2**53) - 1) }
  end

  def content(attrs)
    attrs.each do |field, value|
      if %w[tags rules].include?(field)
        raise ValidationError unless value.is_a?(Array) && value.size <= 64

        value.each { |item| validate_text(item, 128) }
      else
        validate_text(value, field == 'body' ? 32_768 : 255)
      end
    end
    attrs.symbolize_keys
  end

  def service
    @service ||= ::Chartwebprem::Batch1::F03KbDeflection.new(repository: repository, signing_secret_provider: method(:signing_key))
  end
end
