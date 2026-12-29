class Api::V2::Chartwebprem::MultiBrandPortalController < Api::V2::Chartwebprem::OperationsController
  FEATURE = 'R21-F08'.freeze
  REQUIRED = %w[portal_id locale brand_name domain capabilities].freeze
  ALLOWED = (REQUIRED + %w[theme runtime abi_version]).freeze

  rescue_from ArgumentError do
    render json: { error: 'invalid_portal_manifest' }, status: :bad_request
  end

  def index
    render json: { portals: service.list_portals(tenant_id: principal[:tenant_id], limit: 100) }
  end

  def show
    render json: service.get_portal(tenant_id: principal[:tenant_id], id: record_id, abi_version: request.path_parameters[:abi_version])
  end

  def create
    token = key
    envelope = bind(key: token) { |data| service.create_portal(**principal, **data, idempotency_key: token) }
    render json: envelope, status: envelope.dig(:record, :replayed) ? :ok : :created
  end

  def update
    expected = version
    envelope = bind(id: record_id) { |data| service.update_portal(**principal, **data, id: record_id, expected_version: expected) }
    render json: envelope
  end

  def execute_hook
    expected = version
    hook = fields(%w[hook], %w[hook]).fetch('hook')
    render json: service.execute_isolate_hook(**principal, id: record_id, hook: hook, expected_version: expected)
  end

  def destroy
    remove
  end

  private

  def bind(**, &)
    params = fields(ALLOWED, REQUIRED).symbolize_keys
    host = validate_text(params[:domain], 253).downcase
    validate_text(params[:brand_name], 100)
    raise ValidationError unless params[:capabilities].is_a?(Array) && (%w[render_theme custom_domain] - params[:capabilities]).empty?

    brand = ::Chartwebprem::PortalBrand.lookup(host)
    raise NotFoundError unless brand

    brand.bind(Current.account, params, **, &)
  end

  def service
    @service ||= ::Chartwebprem::Batch2::F08MultiBrandPortal.new(repo: repository)
  end
end
