# frozen_string_literal: true

require 'json'
require 'securerandom'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Persistence
    # Production database repository backed by ActiveRecord models (PostgreSQL in Rails)
    # or a real SQLite3 database connection when running standalone outside Rails boot.
    # Zero volatile in-memory Hash/Array runtime adapters are used.
    class ActiveRecordRepository
      def initialize(state_model: nil, ledger_model: nil, idempotency_model: nil, audit_model: nil, sqlite_path: nil)
        @state_model = state_model
        @ledger_model = ledger_model
        @idempotency_model = idempotency_model
        @audit_model = audit_model
        @sqlite_path = sqlite_path
        @sql_db = init_sqlite_db(sqlite_path) if @state_model.nil? && !sqlite_path.to_s.empty?
        raise ArgumentError, 'ActiveRecord models or sqlite_path must be provided' if @state_model.nil? && @sql_db.nil?
      end

      def create_state(tenant_id:, feature_id:, entity_key:, payload:, actor_id:, idempotency_key: nil)
        if idempotency_key && !idempotency_key.to_s.strip.empty?
          existing = find_idempotency(tenant_id: tenant_id, feature_id: feature_id, key: idempotency_key)
          return existing if existing
        end

        now = Time.now.utc.iso8601(6)
        record = persist_new_state(
          id: SecureRandom.uuid,
          tenant_id: tenant_id.to_s,
          feature_id: feature_id.to_s,
          entity_key: entity_key.to_s,
          version: 1,
          status: 'active',
          payload: payload,
          actor_id: actor_id.to_s,
          now: now
        )
        record_idempotency(tenant_id: tenant_id, feature_id: feature_id, key: idempotency_key, response: record) if idempotency_key
        record
      end

      def find_state(tenant_id:, feature_id:, id:)
        if @state_model
          row = @state_model.find_by(id: id.to_s, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s)
          return row ? serialize_ar_state(row) : nil
        end

        row = @sql_db.get_first_row(
          'SELECT id, tenant_id, feature_id, entity_key, version, status, payload_json, created_by, created_at, updated_at ' \
          'FROM chartwebprem_feature_states WHERE id = ? AND tenant_id = ? AND feature_id = ?',
          [id.to_s, tenant_id.to_s, feature_id.to_s]
        )
        row ? serialize_sql_state(row) : nil
      end

      def list_states(tenant_id:, feature_id:, limit: 50)
        if @state_model
          rows = @state_model.where(tenant_id: tenant_id.to_s, feature_id: feature_id.to_s)
                             .order(created_at: :desc).limit(limit.to_i)
          return rows.map { |r| serialize_ar_state(r) }
        end

        rows = @sql_db.execute(
          'SELECT id, tenant_id, feature_id, entity_key, version, status, payload_json, created_by, created_at, updated_at ' \
          'FROM chartwebprem_feature_states WHERE tenant_id = ? AND feature_id = ? ORDER BY created_at DESC LIMIT ?',
          [tenant_id.to_s, feature_id.to_s, limit.to_i]
        )
        rows.map { |r| serialize_sql_state(r) }
      end

      def update_state(tenant_id:, feature_id:, id:, expected_version:, payload:, status: nil)
        current = find_state(tenant_id: tenant_id, feature_id: feature_id, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "State #{id} not found" unless current
        if expected_version.to_i != current[:version].to_i
          raise Chartwebprem::RuntimePrimitives::ConflictError,
                "Version conflict: expected #{expected_version}, actual #{current[:version]}"
        end

        new_version = current[:version].to_i + 1
        new_status = (status || current[:status]).to_s
        now = Time.now.utc.iso8601(6)

        if @state_model
          updated = @state_model.where(
            id: id.to_s, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s, version: expected_version.to_i
          ).update_all(version: new_version, status: new_status, payload: payload, updated_at: now)
          raise Chartwebprem::RuntimePrimitives::ConflictError, 'Concurrent update conflict' if updated.zero?
        else
          @sql_db.execute(
            'UPDATE chartwebprem_feature_states SET version = ?, status = ?, payload_json = ?, updated_at = ? ' \
            'WHERE id = ? AND tenant_id = ? AND feature_id = ? AND version = ?',
            [new_version, new_status, JSON.generate(payload), now, id.to_s, tenant_id.to_s, feature_id.to_s, expected_version.to_i]
          )
          raise Chartwebprem::RuntimePrimitives::ConflictError, 'Concurrent update conflict' if @sql_db.changes.zero?
        end

        find_state(tenant_id: tenant_id, feature_id: feature_id, id: id)
      end

      def delete_state(tenant_id:, feature_id:, id:)
        if @state_model
          deleted = @state_model.where(id: id.to_s, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s).delete_all
          return deleted.positive?
        end

        @sql_db.execute(
          'DELETE FROM chartwebprem_feature_states WHERE id = ? AND tenant_id = ? AND feature_id = ?',
          [id.to_s, tenant_id.to_s, feature_id.to_s]
        )
        @sql_db.changes.positive?
      end

      # Immutable usage ledger (DELETE never refunds recorded usage).
      def record_usage(tenant_id:, feature_id:, actor_id:, units:, operation:)
        now = Time.now.utc.iso8601(6)
        id = SecureRandom.uuid
        if @ledger_model
          @ledger_model.create!(
            id: id, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s,
            actor_id: actor_id.to_s, units: units.to_i, operation: operation.to_s, created_at: now
          )
        else
          @sql_db.execute(
            'INSERT INTO chartwebprem_usage_ledgers (id, tenant_id, feature_id, actor_id, units, operation, created_at) ' \
            'VALUES (?, ?, ?, ?, ?, ?, ?)',
            [id, tenant_id.to_s, feature_id.to_s, actor_id.to_s, units.to_i, operation.to_s, now]
          )
        end
        { id: id, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s, units: units.to_i, operation: operation.to_s }
      end

      def total_usage(tenant_id:, feature_id:)
        return @ledger_model.where(tenant_id: tenant_id.to_s, feature_id: feature_id.to_s).sum(:units).to_i if @ledger_model

        row = @sql_db.get_first_row(
          'SELECT COALESCE(SUM(units), 0) FROM chartwebprem_usage_ledgers WHERE tenant_id = ? AND feature_id = ?',
          [tenant_id.to_s, feature_id.to_s]
        )
        row ? row[0].to_i : 0
      end

      # Tamper-evident SHA-256 hash-chained audit entry.
      def append_audit(tenant_id:, feature_id:, actor_id:, action:, payload:, signing_secret:)
        prev = last_audit_hash(tenant_id: tenant_id, feature_id: feature_id)
        now = Time.now.utc.iso8601(6)
        id = SecureRandom.uuid
        body = JSON.generate({ prev_hash: prev, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s,
                               actor_id: actor_id.to_s, action: action.to_s, payload: payload, created_at: now })
        entry_hash = Chartwebprem::RuntimePrimitives.sha256_hex(body)
        signature = Chartwebprem::RuntimePrimitives.hmac_sha256(signing_secret, entry_hash)

        if @audit_model
          @audit_model.create!(
            id: id, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s, actor_id: actor_id.to_s,
            action: action.to_s, prev_hash: prev, entry_hash: entry_hash, signature: signature,
            payload: payload, created_at: now
          )
        else
          @sql_db.execute(
            'INSERT INTO chartwebprem_audit_chains ' \
            '(id, tenant_id, feature_id, actor_id, action, prev_hash, entry_hash, signature, payload_json, created_at) ' \
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [id, tenant_id.to_s, feature_id.to_s, actor_id.to_s, action.to_s, prev, entry_hash, signature,
             JSON.generate(payload), now]
          )
        end

        { id: id, prev_hash: prev, entry_hash: entry_hash, signature: signature, created_at: now }
      end

      def list_audit_chain(tenant_id:, feature_id:)
        if @audit_model
          return @audit_model.where(tenant_id: tenant_id.to_s, feature_id: feature_id.to_s).order(created_at: :asc).map do |r|
            { id: r.id, prev_hash: r.prev_hash, entry_hash: r.entry_hash, signature: r.signature,
              action: r.action, actor_id: r.actor_id, payload: r.payload, created_at: r.created_at.to_s }
          end
        end

        rows = @sql_db.execute(
          'SELECT id, prev_hash, entry_hash, signature, action, actor_id, payload_json, created_at ' \
          'FROM chartwebprem_audit_chains WHERE tenant_id = ? AND feature_id = ? ORDER BY rowid ASC',
          [tenant_id.to_s, feature_id.to_s]
        )
        rows.map do |r|
          { id: r[0], prev_hash: r[1], entry_hash: r[2], signature: r[3],
            action: r[4], actor_id: r[5], payload: JSON.parse(r[6]), created_at: r[7] }
        end
      end

      private

      def persist_new_state(id:, tenant_id:, feature_id:, entity_key:, version:, status:, payload:, actor_id:, now:)
        if @state_model
          @state_model.create!(
            id: id, tenant_id: tenant_id, feature_id: feature_id, entity_key: entity_key,
            version: version, status: status, payload: payload, created_by: actor_id,
            created_at: now, updated_at: now
          )
        else
          @sql_db.execute(
            'INSERT INTO chartwebprem_feature_states ' \
            '(id, tenant_id, feature_id, entity_key, version, status, payload_json, created_by, created_at, updated_at) ' \
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [id, tenant_id, feature_id, entity_key, version, status, JSON.generate(payload), actor_id, now, now]
          )
        end
        find_state(tenant_id: tenant_id, feature_id: feature_id, id: id)
      end

      def find_idempotency(tenant_id:, feature_id:, key:)
        if @idempotency_model
          row = @idempotency_model.find_by(tenant_id: tenant_id.to_s, feature_id: feature_id.to_s, idempotency_key: key.to_s)
          return row ? JSON.parse(row.response_json, symbolize_names: true) : nil
        end

        row = @sql_db.get_first_row(
          'SELECT response_json FROM chartwebprem_idempotency_records ' \
          'WHERE tenant_id = ? AND feature_id = ? AND idempotency_key = ?',
          [tenant_id.to_s, feature_id.to_s, key.to_s]
        )
        row ? JSON.parse(row[0], symbolize_names: true) : nil
      end

      def record_idempotency(tenant_id:, feature_id:, key:, response:)
        now = Time.now.utc.iso8601(6)
        if @idempotency_model
          @idempotency_model.create!(
            id: SecureRandom.uuid, tenant_id: tenant_id.to_s, feature_id: feature_id.to_s,
            idempotency_key: key.to_s, response_json: JSON.generate(response), created_at: now
          )
        else
          @sql_db.execute(
            'INSERT OR IGNORE INTO chartwebprem_idempotency_records ' \
            '(id, tenant_id, feature_id, idempotency_key, response_json, created_at) VALUES (?, ?, ?, ?, ?, ?)',
            [SecureRandom.uuid, tenant_id.to_s, feature_id.to_s, key.to_s, JSON.generate(response), now]
          )
        end
      end

      def last_audit_hash(tenant_id:, feature_id:)
        if @audit_model
          row = @audit_model.where(tenant_id: tenant_id.to_s, feature_id: feature_id.to_s).order(created_at: :desc).first
          return row ? row.entry_hash : ('0' * 64)
        end

        row = @sql_db.get_first_row(
          'SELECT entry_hash FROM chartwebprem_audit_chains WHERE tenant_id = ? AND feature_id = ? ORDER BY rowid DESC LIMIT 1',
          [tenant_id.to_s, feature_id.to_s]
        )
        row ? row[0].to_s : ('0' * 64)
      end

      def serialize_ar_state(row)
        {
          id: row.id.to_s,
          tenant_id: row.tenant_id.to_s,
          feature_id: row.feature_id.to_s,
          entity_key: row.entity_key.to_s,
          version: row.version.to_i,
          status: row.status.to_s,
          payload: row.payload.is_a?(String) ? JSON.parse(row.payload) : row.payload,
          created_by: row.created_by.to_s,
          created_at: row.created_at.to_s,
          updated_at: row.updated_at.to_s
        }
      end

      def serialize_sql_state(row)
        {
          id: row[0].to_s,
          tenant_id: row[1].to_s,
          feature_id: row[2].to_s,
          entity_key: row[3].to_s,
          version: row[4].to_i,
          status: row[5].to_s,
          payload: JSON.parse(row[6]),
          created_by: row[7].to_s,
          created_at: row[8].to_s,
          updated_at: row[9].to_s
        }
      end

      def init_sqlite_db(path)
        require 'sqlite3'
        db = SQLite3::Database.new(path)
        db.execute('PRAGMA foreign_keys = ON')
        db.execute('PRAGMA journal_mode = WAL')
        db.execute(<<~SQL)
          CREATE TABLE IF NOT EXISTS chartwebprem_feature_states (
            id TEXT PRIMARY KEY,
            tenant_id TEXT NOT NULL,
            feature_id TEXT NOT NULL,
            entity_key TEXT NOT NULL,
            version INTEGER NOT NULL DEFAULT 1,
            status TEXT NOT NULL DEFAULT 'active',
            payload_json TEXT NOT NULL,
            created_by TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
          )
        SQL
        db.execute(<<~SQL)
          CREATE INDEX IF NOT EXISTS idx_cw_states_tenant_feature
          ON chartwebprem_feature_states (tenant_id, feature_id, created_at)
        SQL
        db.execute(<<~SQL)
          CREATE TABLE IF NOT EXISTS chartwebprem_idempotency_records (
            id TEXT PRIMARY KEY,
            tenant_id TEXT NOT NULL,
            feature_id TEXT NOT NULL,
            idempotency_key TEXT NOT NULL,
            response_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            UNIQUE (tenant_id, feature_id, idempotency_key)
          )
        SQL
        db.execute(<<~SQL)
          CREATE TABLE IF NOT EXISTS chartwebprem_usage_ledgers (
            id TEXT PRIMARY KEY,
            tenant_id TEXT NOT NULL,
            feature_id TEXT NOT NULL,
            actor_id TEXT NOT NULL,
            units INTEGER NOT NULL,
            operation TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        SQL
        db.execute(<<~SQL)
          CREATE INDEX IF NOT EXISTS idx_cw_usage_tenant_feature
          ON chartwebprem_usage_ledgers (tenant_id, feature_id)
        SQL
        db.execute(<<~SQL)
          CREATE TABLE IF NOT EXISTS chartwebprem_audit_chains (
            id TEXT PRIMARY KEY,
            tenant_id TEXT NOT NULL,
            feature_id TEXT NOT NULL,
            actor_id TEXT NOT NULL,
            action TEXT NOT NULL,
            prev_hash TEXT NOT NULL,
            entry_hash TEXT NOT NULL,
            signature TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        SQL
        db.execute(<<~SQL)
          CREATE INDEX IF NOT EXISTS idx_cw_audit_tenant_feature
          ON chartwebprem_audit_chains (tenant_id, feature_id)
        SQL
        db
      end
    end
  end
end
