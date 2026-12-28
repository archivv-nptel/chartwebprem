module Chartwebprem::Batch1::ArticleSnapshot
  private

  def initial_payload(content, node_id)
    node = node_id.to_s.strip.empty? ? 'primary' : node_id.to_s
    digest = content_digest(content)
    content.merge(
      'lamport_clock' => 1,
      'winner_lamport' => 1,
      'vector_clock' => { node => 1 },
      'snapshot_digest' => digest,
      'deltas' => [],
      'compacted_count' => 0
    )
  end

  def build_compacted_payload(payload)
    digest = content_digest(extract_content(payload))
    existing_digest = payload['snapshot_digest'].to_s
    if !existing_digest.empty? && existing_digest != digest
      raise Chartwebprem::RuntimePrimitives::ConflictError,
            'Snapshot digest mismatch before compaction'
    end

    pruned = Array(payload['deltas']).length
    compacted = payload.merge(
      'deltas' => [],
      'snapshot_digest' => digest,
      'compacted_count' => payload['compacted_count'].to_i + pruned
    )
    [compacted, pruned]
  end

  def extract_content(hash)
    {
      'title' => hash['title'].to_s,
      'body' => hash['body'].to_s,
      'tags' => Array(hash['tags']).sort,
      'rules' => Array(hash['rules']).sort
    }
  end

  def content_digest(content)
    Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(extract_content(content)))
  end
end
