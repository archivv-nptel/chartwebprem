# frozen_string_literal: true

module Chartwebprem::Batch1::CitationRanking
  private

  def tokenize_query!(query)
    tokens = tokenize(query.to_s).uniq
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'query must contain searchable terms' if tokens.empty?

    tokens
  end

  def tokenize(text)
    text.downcase.scan(/[[:alnum:]\p{M}]+/u).reject { |t| t.length < 2 || self.class::STOP_WORDS.include?(t) }
  end

  def validated_threshold!(value)
    num = Float(value)
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'min_confidence must be between 0.0 and 1.0' unless (0.0..1.0).cover?(num)

    num
  rescue ArgumentError, TypeError
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'min_confidence must be a valid number'
  end

  def score_articles(articles, q_tokens)
    articles.map do |article|
      p = article[:payload]
      raise Chartwebprem::RuntimePrimitives::ConflictError unless p['snapshot_digest'] == content_digest(p)

      raw = field_overlap_score(p, q_tokens)
      score = [raw, 1.0].min.round(4)
      spans = extract_citation_spans(article[:id], p, q_tokens)
      { article_id: article[:id], title: p['title'], score: score, citations: spans }
    end
  end

  def field_overlap_score(payload, q_tokens)
    t_hits = (tokenize(payload.fetch('title')).uniq & q_tokens).length * 2.0
    b_tokens = tokenize(payload.fetch('body')).tally
    b_hits = (b_tokens.keys & q_tokens).length
    tf_bonus = q_tokens.sum { |tok| [b_tokens.fetch(tok, 0) - 1, 0].max } * 0.1
    (t_hits + b_hits + metadata_score(payload, q_tokens) + tf_bonus) / (q_tokens.length * 2.5)
  end

  def metadata_score(payload, q_tokens)
    text = (payload['tags'] + payload['rules']).join(' ')
    (tokenize(text).uniq & q_tokens).length * 1.5
  end

  def extract_citation_spans(article_id, payload, q_tokens)
    body = payload['body'].to_s
    spans = []
    offset = 0
    body.split(/(?<=[.!?])\s+/).each do |sentence|
      idx = body.index(sentence, offset) || offset
      offset = idx + sentence.length
      hits = (tokenize(sentence).uniq & q_tokens).length
      next if hits.zero?

      spans << {
        article_id: article_id, title: payload['title'], span: sentence.strip,
        start_offset: idx, end_offset: offset, hits: hits
      }
    end
    spans.sort_by { |s| [-s[:hits], s[:start_offset]] }.first(3)
  end

  def build_deflection_result(best, threshold)
    if best && best[:citations].any? && best[:score] >= threshold
      {
        deflected: true, decision: 'autonomous_deflect', confidence: best[:score],
        min_confidence: threshold, article_id: best[:article_id],
        citations: best[:citations], answer_excerpt: best[:citations].first&.dig(:span)
      }
    else
      {
        deflected: false, decision: 'escalate_to_agent', confidence: best ? best[:score] : 0.0,
        min_confidence: threshold, article_id: nil, citations: [], answer_excerpt: nil
      }
    end
  end
end
