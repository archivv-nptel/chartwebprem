# frozen_string_literal: true

module Chartwebprem::Batch1::ArticleReconciliation
  private

  def build_causal_delta(payload, attrs)
    node = (attrs[:node_id] || 'primary').to_s
    cur_vc = payload['vector_clock'] || {}
    next_vc = attrs[:vector_clock] || cur_vc.merge(node => cur_vc.fetch(node, 0).to_i + 1)
    {
      'title' => attrs.fetch(:title, payload['title']),
      'body' => attrs.fetch(:body, payload['body']),
      'tags' => attrs.fetch(:tags, payload['tags']),
      'rules' => attrs.fetch(:rules, payload['rules']),
      'node_id' => node,
      'lamport_clock' => attrs[:lamport_clock] || (payload['lamport_clock'].to_i + 1),
      'vector_clock' => next_vc
    }
  end

  def merge_payload(current, raw_delta)
    raise Chartwebprem::RuntimePrimitives::ConflictError unless current['snapshot_digest'] == content_digest(current)

    incoming = normalize_delta(current, raw_delta)
    known = current['deltas'].find { |delta| delta['id'] == incoming['delta_id'] }
    raise Chartwebprem::RuntimePrimitives::ConflictError if known && known['digest'] != incoming['digest']

    return [current, 'duplicate'] if known

    reconcile(current, incoming)
  end

  def reconcile(current, incoming)
    outcome = resolve_winner(current, incoming)
    retain = outcome == 'current_retained'
    winner = retain ? extract_content(current) : extract_content(incoming)
    win_lamport = retain ? current.fetch('winner_lamport', current['lamport_clock']).to_i : incoming['lamport_clock']
    merged_vc = merge_vector_clocks(current['vector_clock'] || {}, incoming['vector_clock'])
    merged_lamport = [current['lamport_clock'].to_i, incoming['lamport_clock']].max + 1
    deltas = append_delta(current['deltas'], incoming)
    [winner.merge(
      'lamport_clock' => merged_lamport, 'winner_lamport' => win_lamport,
      'vector_clock' => merged_vc, 'snapshot_digest' => content_digest(winner),
      'deltas' => deltas, 'compacted_count' => current['compacted_count'].to_i
    ), outcome]
  end

  def append_delta(existing, incoming)
    entry = {
      'id' => incoming['delta_id'],
      'digest' => incoming['digest'],
      'lamport' => incoming['lamport_clock']
    }
    (Array(existing) + [entry]).sort_by { |d| [d['lamport'], d['digest'], d['id']] }.last(256)
  end

  def normalize_delta(current, raw)
    d = raw.transform_keys(&:to_s)
    content = validated_content!(
      title: d.fetch('title', current['title']),
      body: d.fetch('body', current['body']),
      tags: d.fetch('tags', current['tags']),
      rules: d.fetch('rules', current['rules'])
    )
    vc = (d['vector_clock'] || {}).transform_keys(&:to_s).transform_values(&:to_i)
    digest = content_digest(content)
    content.merge(
      'lamport_clock' => d.fetch('lamport_clock', current['lamport_clock'].to_i + 1).to_i,
      'vector_clock' => vc,
      'digest' => digest,
      'delta_id' => (d['delta_id'] || Chartwebprem::RuntimePrimitives.sha256_hex([digest, vc.sort])).to_s
    )
  end

  def resolve_winner(current, incoming)
    vc_cmp = compare_vector_clocks(current['vector_clock'] || {}, incoming['vector_clock'])
    return 'incoming_applied' if vc_cmp == :incoming_dominates
    return 'current_retained' if vc_cmp == :current_dominates

    cur_lamport = current.fetch('winner_lamport', current['lamport_clock']).to_i
    cur_pair = [cur_lamport, content_digest(extract_content(current))]
    inc_pair = [incoming['lamport_clock'], incoming['digest']]
    (inc_pair <=> cur_pair) >= 0 ? 'concurrent_incoming_won' : 'current_retained'
  end

  def compare_vector_clocks(cur_vc, inc_vc)
    keys = (cur_vc.keys | inc_vc.keys)
    cur_ahead = keys.any? { |k| cur_vc.fetch(k, 0).to_i > inc_vc.fetch(k, 0).to_i }
    inc_ahead = keys.any? { |k| inc_vc.fetch(k, 0).to_i > cur_vc.fetch(k, 0).to_i }
    return :incoming_dominates if inc_ahead && !cur_ahead
    return :current_dominates if cur_ahead && !inc_ahead

    :concurrent
  end

  def merge_vector_clocks(cur_vc, inc_vc)
    (cur_vc.keys | inc_vc.keys).sort.index_with do |k|
      [cur_vc.fetch(k, 0).to_i, inc_vc.fetch(k, 0).to_i].max
    end
  end
end
