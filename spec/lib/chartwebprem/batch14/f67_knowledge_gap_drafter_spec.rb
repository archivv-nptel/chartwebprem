# frozen_string_literal: true

require 'fileutils'
require 'time'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch14/f67_knowledge_gap_drafter'

RSpec.describe Chartwebprem::Batch14::F67KnowledgeGapDrafter do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f67_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'holds draft in draft_awaiting_review until human_approved transitions it to published with 90-day expiry' do
    created = service.create_draft(
      tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: 'billing-invoice-pdf-404',
      article_title: 'Fixing missing invoice PDF downloads',
      draft_markdown: '## Resolution\nClear browser cache and retry download.',
      resolved_ticket_count: 14, idempotency_key: 'idem-f67-1'
    )
    payload = created[:record][:payload]
    expect(payload['publish_status']).to eq('draft_awaiting_review')
    expect(payload['human_approved']).to be(false)
    expect(payload['synthesis_mode']).to eq('r38_article_synthesizer')
    expect(payload['degraded_mode']).to be(false)
    expect(payload['review_expiry_days']).to eq(90)
    expect(Time.iso8601(payload['expires_at_utc'])).to be > Time.now.utc + (89 * 86_400)
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)

    approved = service.update_draft(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: created[:record][:id],
      expected_version: created[:record][:version], human_approved: true
    )
    expect(approved[:record][:payload]['publish_status']).to eq('published')
    expect(approved[:record][:payload]['human_approved']).to be(true)
    expect(approved[:record][:payload]['review_expiry_days']).to eq(90)
  end

  it 'validates required fields, enforces degraded gap_queue_only, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_draft(
        tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: 'sso-loop',
        article_title: '   ', draft_markdown: 'Steps to fix SSO loop.'
      )
    end.to raise_error(ArgumentError, /article_title is required/)

    expect do
      service.create_draft(
        tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: '',
        article_title: 'Valid title', draft_markdown: 'Steps.'
      )
    end.to raise_error(ArgumentError, /gap_cluster_key is required/)

    expect do
      service.create_draft(
        tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: 'sso-loop',
        article_title: 'Valid title', draft_markdown: '   '
      )
    end.to raise_error(ArgumentError, /draft_markdown is required/)

    expect do
      service.create_draft(
        tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: 'sso-loop',
        article_title: 'Valid title', draft_markdown: 'Steps.', resolved_ticket_count: 0
      )
    end.to raise_error(ArgumentError, /resolved_ticket_count/)

    expect do
      service.create_draft(
        tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: 'sso-loop',
        article_title: 'Valid title', draft_markdown: 'Steps.', human_approved: 'yes'
      )
    end.to raise_error(ArgumentError, /human_approved/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_draft(
      tenant_id: 'acct-deg', actor_id: 'agent-1', gap_cluster_key: 'webhook-timeout',
      article_title: 'Handling webhook timeouts', draft_markdown: 'Check retry backoff.'
    )
    expect(deg[:record][:payload]['synthesis_mode']).to eq('gap_queue_only')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_draft(
      tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: 'api-429',
      article_title: 'Rate limit retries', draft_markdown: 'Use exponential backoff.', idempotency_key: 'idem-1'
    )
    replay = service.create_draft(
      tenant_id: 'acct-1', actor_id: 'agent-1', gap_cluster_key: 'api-429',
      article_title: 'Rate limit retries', draft_markdown: 'Use exponential backoff.', idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_draft(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_draft(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
        expected_version: 9, article_title: 'Updated title'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_draft(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
