# A declarative, bounded look and feel. User-provided programs, resource URLs
# and arbitrary CSS are never loaded into the portal or its worker.
class Chartwebprem::PortalManifest
  CAPABILITIES = %w[read_articles render_theme custom_domain search_index].freeze
  HOOKS = %w[init mount render teardown].freeze
  STATES = %w[initialized mounted rendered terminated].freeze
  NEXT = { nil => %w[init], 'init' => %w[mount teardown], 'mount' => %w[render teardown],
           'render' => %w[render teardown], 'teardown' => %w[init] }.freeze
  VERSIONS = %w[v1 v2].freeze
  COLOR = /\A#[a-fA-F0-9]{6}\z/

  def self.digest(data)
    Chartwebprem::RuntimePrimitives.sha256_hex(canonical(data.except('bundle_sha256')))
  end

  def self.canonical(value)
    case value
    when Hash then value.sort.to_h.transform_values { |v| canonical(v) }
    when Array then value.map { |v| canonical(v) }
    else value
    end
  end

  def initialize(payload = {})
    @data = payload.stringify_keys
  end

  def build(brand_name:, domain:, capabilities:, **options)
    name = brand_name.to_s.strip
    raise ArgumentError unless name.present? && name.bytesize <= 100 && name.exclude?("\0")
    raise ArgumentError unless domain.is_a?(String) && domain.match?(/\A[a-zA-Z0-9.-]{1,253}\z/)

    validate_options!(options)
    @data = { 'brand_name' => name, 'domain' => domain.downcase, 'capabilities' => manifest(capabilities),
              'theme' => colors(options.fetch(:theme, {})), 'runtime' => 'wasm', 'abi_version' => options.fetch(:abi_version, 'v1'),
              'current_hook' => nil, 'lifecycle_history' => [], 'binding' => options[:binding] }
    finish('scheduled', options.fetch(:degraded))
  end

  def transition(hook, actor, context, degraded)
    raise ArgumentError, 'Invalid lifecycle transition' unless NEXT.fetch(@data['current_hook']).include?(hook) && context.is_a?(Hash)

    transition = { 'hook' => hook, 'actor_id' => actor.to_s, 'context_keys' => context.keys.map(&:to_s).sort,
                   'executed_at' => Time.current.utc.iso8601, 'degraded_mode' => degraded }
    @data['lifecycle_history'] = @data.fetch('lifecycle_history').last(63) + [transition]
    @data['current_hook'] = hook
    finish(STATES.fetch(HOOKS.index(hook)), degraded)
  end

  def project(version)
    raise ArgumentError unless VERSIONS.include?(version)

    if version == 'v1'
      return @data.slice('brand_name', 'domain', 'capabilities', 'theme', 'runtime', 'degraded_mode',
                         'bundle_sha256').merge('abi_version' => 'v1')
    end

    { 'abi_version' => 'v2', 'identity' => @data.slice('brand_name', 'domain'), 'sandbox' => @data.slice('runtime', 'capabilities', 'isolate_status'),
      'presentation' => @data.slice('theme', 'static_fallback'), 'integrity' => @data.slice('bundle_sha256'),
      'lifecycle' => { 'current_hook' => @data['current_hook'], 'history' => @data.fetch('lifecycle_history') } }
  end

  private

  def validate_options!(options)
    raise ArgumentError unless options.except(:degraded, :binding, :runtime, :theme, :abi_version).empty?
    raise ArgumentError unless options.fetch(:runtime, 'wasm') == 'wasm' && VERSIONS.include?(options.fetch(:abi_version, 'v1'))
  end

  def manifest(capabilities)
    raise ArgumentError unless capabilities.is_a?(Array) && capabilities.any?
    raise ArgumentError, 'Unauthorized capabilities requested' unless (capabilities - CAPABILITIES).empty?

    capabilities.uniq.sort
  end

  def colors(theme)
    raise ArgumentError unless theme.is_a?(Hash) && (theme.keys.map(&:to_s) - %w[primary_color accent]).empty?
    raise ArgumentError unless theme.values.all? { |value| value.is_a?(String) && COLOR.match?(value) }

    theme.stringify_keys
  end

  def finish(status, degraded)
    @data['degraded_mode'] = degraded
    @data['static_fallback'] = degraded
    @data['isolate_status'] = degraded ? 'static_fallback' : status
    @data.delete('static_html_shell')
    if degraded
      name = ERB::Util.html_escape(@data['brand_name'])
      @data['static_html_shell'] = %(<strong data-mode="static-fallback">#{name}</strong>)
    end
    @data['bundle_sha256'] = self.class.digest(@data)
    @data
  end
end
