# Operators bind DNS and TLS proof to a specific account and portal. An
# administrator who can edit custom_domain cannot issue that proof.
class Chartwebprem::PortalBrand
  include Chartwebprem::RuntimePrimitives
  FEATURE = 'operations.R21-F08'.freeze

  def self.lookup(host)
    registry = JSON.parse(ENV.fetch('CHARTWEBPREM_VERIFIED_PORTALS', '{}'))
    raise ValidationError unless registry.is_a?(Hash)
    return unless registry.key?(host)

    entry = registry.fetch(host)
    raise ValidationError unless entry.is_a?(Hash) && valid_owner?(entry)

    new(host, entry)
  rescue JSON::ParserError
    raise ValidationError
  end

  def self.valid_owner?(entry)
    %w[account_id portal_id].all? { |k| entry[k].is_a?(Integer) && entry[k].positive? }
  end

  def initialize(host, entry)
    @host = host
    @owner = { id: entry.fetch('portal_id'), account_id: entry.fetch('account_id') }
  end

  def portal
    Portal.active.find_by!(**@owner, custom_domain: @host)
  end

  def bind(account, params, id: nil, key: nil)
    raise NotFoundError unless account.id == @owner[:account_id] && params[:portal_id].eql?(@owner[:id])

    account.with_lock do
      target = portal.lock!
      locale = params.fetch(:locale)
      validate!(target, locale)
      existing = records(target, locale)
      existing = existing.where.not(id: id) if id
      raise ConflictError if existing.exists? && !replay?(existing, key)

      yield params.except(:portal_id, :locale).merge(binding: binding_for(target, locale))
    end
  end

  def presentation(target, locale)
    validate!(target, locale)
    data = records(target, locale).pick(:payload)
    return unless data && data['binding'] == binding_for(target, locale)
    raise ConflictError unless data['domain'] == @host && data['bundle_sha256'] == Chartwebprem::PortalManifest.digest(data)
    return unless data['current_hook'] == 'render' && data['capabilities'].include?('render_theme')

    apply_theme(target, locale, data)
    data
  end

  private

  def apply_theme(target, locale, data)
    label = data.fetch('brand_name')
    translations = { locale => { 'name' => label, 'page_title' => label } }
    target.config = target.config.deep_merge('locale_translations' => translations)
    target.name = label
    target.color = data.dig('theme', 'primary_color') || target.color
  end

  def validate!(target, locale)
    raise NotFoundError unless target.account.active? && target.account.feature_enabled?('help_center')
    raise NotFoundError unless target.public_locale_codes.include?(locale) && target.custom_domain == @host
  end

  def binding_for(target, locale)
    { 'portal_id' => target.id, 'locale' => locale, 'revision' => target.ssl_settings.fetch('brand_revision', 'initial') }
  end

  def records(target, locale)
    match = { binding: { portal_id: target.id, locale: locale } }
    Chartwebprem::StateRecord.where(tenant_id: target.account_id, feature_id: FEATURE).where('payload @> ?::jsonb', match.to_json)
  end

  def replay?(existing, key)
    key && Chartwebprem::IdempotencyRecord.exists?(tenant_id: @owner[:account_id], feature_id: FEATURE,
                                                   idempotency_key: key, state_id: existing.select(:id))
  end
end
