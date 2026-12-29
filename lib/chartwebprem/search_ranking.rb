class Chartwebprem::SearchRanking
  include Chartwebprem::RuntimePrimitives

  def lexical(documents, query)
    terms = tokenize(query).uniq.first(32)
    tokens = documents.transform_values { |text| tokenize(text) }
    return [] if tokens.empty? || terms.empty?

    avg = tokens.values.sum(&:length).to_f / tokens.size
    idf = weights(terms, tokens)
    scores = tokens.transform_values { |words| score(words, idf, avg) }
    order(scores.select { |_, value| value.positive? })
  end

  def fuse(lexical, neighbors)
    scores = Hash.new(0.0)
    [lexical, neighbors].each do |ranking|
      ranking.each_with_index { |id, index| scores[id] += 1.0 / (61 + index) }
    end
    order(scores)
  end

  def quantize_int8(vector)
    validate_vector!(vector)
    norm = Math.sqrt(vector.sum { |value| value.to_f**2 })
    return Array.new(vector.length, 0) if norm.zero?

    vector.map { |value| (127 * value / norm).round.clamp(-127, 127) }
  end

  private

  def validate_vector!(vector)
    raise ValidationError unless vector.is_a?(Array) && vector.size.between?(1, 2048)
    raise ValidationError unless vector.all? { |value| valid_number?(value) }
  end

  def order(scores)
    scores.sort_by { |id, value| [-value, id] }.map(&:first)
  end

  def valid_number?(value)
    value.is_a?(Numeric) && value.finite? && value.abs <= 1_000_000
  end

  def tokenize(text)
    text.downcase.scan(/[[:alnum:]]+/)
  end

  def weights(terms, tokens)
    terms.to_h do |term|
      frequency = tokens.count { |_, words| words.include?(term) }
      [term, Math.log(1.0 + ((tokens.size - frequency + 0.5) / (frequency + 0.5)))]
    end
  end

  def score(words, weights, avg)
    return 0.0 if words.empty?

    frequencies = words.tally
    bias = 1.5 * (0.25 + (0.75 * words.size / avg))
    weights.sum do |term, weight|
      count = frequencies.fetch(term, 0)
      weight * count * 2.5 / (count + bias)
    end
  end
end
