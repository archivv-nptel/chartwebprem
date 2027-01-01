require 'csv'

# Parse a bounded upload once. Report only row numbers and error categories.
class Chartwebprem::ImportSource
  include Chartwebprem::RuntimePrimitives
  COLUMNS = %w[email name external_id].freeze
  MAX_ROWS = 250
  MAX_BYTES = 131_072
  FORMATS = %w[csv json].freeze

  attr_reader :rows, :errors, :sample

  def initialize(data, template)
    @rows = []
    @errors = []
    @emails = {}
    @identities = {}
    @sample = data.fetch('sample', false)
    raise ValidationError unless [true, false].include?(@sample)

    sample ? examples(data, template) : parse(data)
    raise ValidationError if rows.empty? && errors.empty?
  rescue CSV::MalformedCSVError, JSON::ParserError, ArgumentError
    raise ValidationError
  end

  def summary
    { 'valid_count' => rows.size, 'errors' => errors, 'duplicate_count' => errors.count { |entry| entry['reason'] == 'duplicate' },
      'batch_sha256' => Digest::SHA256.hexdigest(rows.to_json), 'sample' => sample }
  end

  private

  def examples(data, template)
    raise ValidationError if data.keys.intersect?(%w[format content mapping])

    %w[Ari Noor].each do |name|
      key = "demo-#{template}-#{name.downcase}"
      add({ 'email' => "#{key}@example.invalid", 'name' => "#{name} (sample)", 'external_id' => key }, rows.size + 1)
    end
  end

  def parse(data)
    text = data.fetch('content', nil)
    raise ValidationError unless text.is_a?(String) && text.bytesize.between?(1, MAX_BYTES) && text.exclude?("\0")
    raise ValidationError unless FORMATS.include?(data['format'])

    @mapping = data.fetch('mapping', COLUMNS.index_with(&:itself))
    raise ValidationError unless valid_mapping?

    text = text.delete_prefix("\uFEFF")
    data['format'] == 'csv' ? parse_csv(text) : parse_json(text)
  end

  def valid_mapping?
    @mapping.is_a?(Hash) && @mapping.keys.sort == COLUMNS.sort && @mapping.values.uniq.size == COLUMNS.size &&
      @mapping.values.all? { |key| key.is_a?(String) && key.present? && key.bytesize <= 64 }
  end

  def validate_headers(columns)
    raise ValidationError unless columns&.size&.between?(3, 32) && columns.uniq == columns && (@mapping.values - columns).empty?
  end

  def parse_csv(text)
    file = CSV.new(text, skip_blanks: true)
    columns = file.shift
    validate_headers(columns)

    file.each.with_index(1) do |values, index|
      raise ValidationError if columns.size != values.size

      mapped(columns.zip(values).to_h, index)
    end
  end

  def parse_json(text)
    records = JSON.parse(text, max_nesting: 3)
    raise ValidationError unless records.is_a?(Array) && records.size <= MAX_ROWS

    records.each.with_index(1) { |row, index| mapped(row, index) }
  end

  def mapped(row, number)
    raise ValidationError unless row.is_a?(Hash) && number <= MAX_ROWS && row.size <= 32

    add(@mapping.transform_values { |field| row[field] }, number)
  end

  def add(row, number)
    unless valid?(row)
      errors << { 'row' => number, 'reason' => 'invalid' }
      return
    end

    email = row['email'].strip.downcase
    external = row['external_id'].strip
    if @emails[email] || @identities[external]
      errors << { 'row' => number, 'reason' => 'duplicate' }
      return
    end

    @emails[email] = @identities[external] = true
    rows << { 'email' => email, 'name' => row['name'].strip, 'external_id' => external }
  end

  def valid?(row)
    return false unless row.values.all? { |value| value.is_a?(String) && value.present? && value.bytesize <= 254 && !value.match?(/[[:cntrl:]]/) }

    row['email'].strip.match?(Devise.email_regexp) && row['external_id'].strip.match?(/\A[a-zA-Z0-9_.:-]{1,96}\z/)
  end
end
