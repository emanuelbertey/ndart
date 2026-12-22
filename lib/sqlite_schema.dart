/// Relay database schema and migrations: event/tag/tombstone
/// tables, NIP-40 expiration, the tag index and the NIP-50
/// FTS5 search index.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'expiration.dart';
import 'event_row.dart';
import 'sqlite_prepared.dart';

/// Creates the base tables and indexes if the database is new:
/// `events`, the denormalized `event_tags` index table (with
/// its date-ordered `(name, value, created_at, event_id)`
/// index, so a tag walk can stop at the REQ limit) and the
/// `borrados_id` / `borrados_coord` tombstone tables. On an
/// older database it also adds the missing
/// `event_tags.created_at` column before that index is built;
/// backfilling old rows is [SqliteSchema.migrateTagDates].
void createEventTables(Database db) {
  db.execute('''
  CREATE TABLE IF NOT EXISTS events (
    id TEXT PRIMARY KEY,
    pubkey TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    kind INTEGER NOT NULL,
    tags TEXT NOT NULL,
    content TEXT NOT NULL,
    sig TEXT NOT NULL,
    expiration INTEGER,
    raw BLOB
  );
  CREATE INDEX IF NOT EXISTS idx_events_pubkey_created
    ON events(pubkey, created_at DESC, id ASC);
  CREATE INDEX IF NOT EXISTS idx_events_kind_created
    ON events(kind, created_at DESC, id ASC);
  CREATE INDEX IF NOT EXISTS idx_events_created
    ON events(created_at DESC, id ASC);
  CREATE TABLE IF NOT EXISTS event_tags (
    event_id TEXT NOT NULL,
    name TEXT NOT NULL,
    value TEXT NOT NULL,
    created_at INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (event_id, name, value)
  );
  CREATE TABLE IF NOT EXISTS borrados_id (
    id TEXT NOT NULL,
    pubkey TEXT NOT NULL,
    PRIMARY KEY (id, pubkey)
  );
  CREATE TABLE IF NOT EXISTS borrados_coord (
    kind INTEGER NOT NULL,
    pubkey TEXT NOT NULL,
    d TEXT NOT NULL,
    hasta INTEGER NOT NULL,
    PRIMARY KEY (kind, pubkey, d)
  );
''');
  // event_tags.created_at denormalized (the event's date):
  // the (name, value, created_at DESC, event_id) index walks
  // a tag already date-ordered and stops at the REQ LIMIT.
  // Without it, `id IN (SELECT ...)` materialized every id
  // of the tag and sorted before the LIMIT: a #t with 30,000
  // matches and limit=50 took 160-324 ms per WebSocket
  // (external bench), and the inverse EXISTS
  // scanned the whole table for a rare tag (57 ms of SQL
  // with 60,000 events against 0.04 entering by the index).
  // The new index also covers the old (name, value) uses —
  // COUNT, deletions, gates — so the old one is dropped. On
  // an old database the table already exists without the
  // column: it is added here (before migrateTags, which
  // indexes with the date) and backfilling old rows is
  // migrateTagDates.
  // raw: the event JSON pre-serialized at insert
  // (sqlite_prepared.dart), so a REQ reply reads the bytes
  // instead of assembling them per query. On an old database
  // the column is added here; backfilling old rows is
  // [SqliteSchema.migrateRaw].
  final eventColumns = db.select('PRAGMA table_info(events)');
  if (!eventColumns.any((f) => f['name'] == 'raw')) {
    db.execute('ALTER TABLE events ADD COLUMN raw BLOB');
  }
  final columns = db.select('PRAGMA table_info(event_tags)');
  if (!columns.any((f) => f['name'] == 'created_at')) {
    db.execute(
      'ALTER TABLE event_tags '
      'ADD COLUMN created_at INTEGER NOT NULL DEFAULT 0',
    );
  }
  db.execute(
    'CREATE INDEX IF NOT EXISTS '
    'idx_event_tags_name_value_created '
    'ON event_tags(name, value, created_at DESC, event_id)',
  );
  db.execute('DROP INDEX IF EXISTS idx_event_tags_name_value');
}

/// One-time migrations for databases created by older versions,
/// each gated by `PRAGMA user_version` so reopening an already
/// migrated database does not rescan it. Run once at startup,
/// after [createEventTables].
class SqliteSchema {
  /// Wraps the open database, its prepared statements and the
  /// expired-event purge callback (called by [migrateExpiration]
  /// on every open, entering through the expiration index).
  SqliteSchema(this._db, this._prepared, this._purgeExpired);

  final Database _db;
  final PreparedStatements _prepared;
  final int Function([int?]) _purgeExpired;

  /// Creates the FTS5 trigram full-text index used by NIP-50
  /// `search` (see sql_query.dart), with external content
  /// (`content='events'`, so text is not duplicated) and
  /// insert/delete/update triggers keeping it in sync —
  /// including NIP-09/40/62 deletions, which go through
  /// DELETE. An older database is indexed once with `rebuild`
  /// when the table first appears.
  /// Kinds whose content is encrypted or private app data
  /// (legacy DM 4, seal 13, gift wrap 1059, app data
  /// 78/30078, private lists 10013, and the other private
  /// kinds the gates already treat apart): their content
  /// is ciphertext, so indexing it in the trigram FTS
  /// buys no search anyone can use, and it was measured
  /// as ~91% of ingest cost on gift wraps (2026-12-20:
  /// 553/s storing 20k wraps with the FTS trigger,
  /// ~7,200/s without it at 5k; the trigram index also
  /// took most of the 803 MB database for 100k events).
  /// Search semantics for every searchable kind are
  /// unchanged; a `search` term can no longer match
  /// inside ciphertext, which is the point.
  static const _ftsExcludedKinds =
      '(4, 13, 1059, 78, 30078, 31234, 1234, 10013)';

  void migrateSearch() {
    final exists = _db
        .select("SELECT 1 FROM sqlite_master WHERE name = 'events_fts'")
        .isNotEmpty;
    _db.execute('''
      CREATE VIRTUAL TABLE IF NOT EXISTS events_fts USING fts5(
        content, content='events', content_rowid='rowid',
        tokenize='trigram');
    ''');
    if (!exists) {
      _db.execute("INSERT INTO events_fts(events_fts) VALUES ('rebuild')");
    }
    // Triggers carry the excluded-kinds WHEN (see
    // [_ftsExcludedKinds]); recreated every open so an
    // older database picks the condition up, and the
    // one-time purge below (user_version 7) removes the
    // ciphertext entries older versions indexed.
    // Search indexing is deferred (relay_config.dart
    // ftsFlushSeconds): the INSERT trigger only queues
    // the rowid in fts_pending (inside the write
    // transaction, so a committed event is never missing
    // from the queue, whatever path inserted it), and
    // the writer flushes the queue in batches.
    // One DELETE trigger does both jobs in order: skip
    // the FTS 'delete' for rows still pending (they were
    // never indexed, and an FTS 'delete' for content the
    // index never saw corrupts it), then drop the
    // pending row. Two triggers raced: SQLite does not
    // promise firing order, and the pending cleanup ran
    // first, un-guarding the FTS delete.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS fts_pending(
        rowid INTEGER PRIMARY KEY);
      DROP TRIGGER IF EXISTS events_fts_ai;
      DROP TRIGGER IF EXISTS events_fts_ad;
      DROP TRIGGER IF EXISTS events_fts_au;
      DROP TRIGGER IF EXISTS fts_pending_ad;
      CREATE TRIGGER events_fts_ai
        AFTER INSERT ON events
        WHEN new.kind NOT IN $_ftsExcludedKinds
        BEGIN
          INSERT OR IGNORE INTO fts_pending(rowid)
            VALUES (new.rowid);
        END;
      CREATE TRIGGER events_fts_ad
        AFTER DELETE ON events
        BEGIN
          INSERT INTO events_fts(events_fts, rowid, content)
            SELECT 'delete', old.rowid, old.content
            WHERE old.kind NOT IN $_ftsExcludedKinds
              AND old.rowid NOT IN (SELECT rowid FROM fts_pending);
          DELETE FROM fts_pending WHERE rowid = old.rowid;
        END;
      CREATE TRIGGER events_fts_au
        AFTER UPDATE OF content ON events
        WHEN old.kind NOT IN $_ftsExcludedKinds
          AND old.rowid NOT IN (SELECT rowid FROM fts_pending)
        BEGIN
          INSERT INTO events_fts(events_fts, rowid, content)
            VALUES ('delete', old.rowid, old.content);
          INSERT INTO events_fts(rowid, content)
            VALUES (new.rowid, new.content);
        END;
    ''');
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version < 7 || !exists) {
      _db.execute(
        "INSERT INTO events_fts(events_fts, rowid, content) "
        "SELECT 'delete', rowid, content FROM events "
        'WHERE kind IN $_ftsExcludedKinds',
      );
      _db.execute('PRAGMA user_version = 7');
    }
  }

  /// Adds the NIP-40 `expiration` column to older databases,
  /// backfills it once from the stored tags (`user_version` 2,
  /// after the 1 from [migrateTags]), builds the purge index,
  /// and always purges already-expired events. If the process
  /// dies mid-backfill the version has not risen yet, so the
  /// next open repeats it.
  void migrateExpiration() {
    final columns = _db.select('PRAGMA table_info(events)');
    if (!columns.any((f) => f['name'] == 'expiration')) {
      _db.execute('ALTER TABLE events ADD COLUMN expiration INTEGER');
    }
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_events_expiration '
      'ON events(expiration)',
    );
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version < 2) {
      final rows = _db.select(
        "SELECT * FROM events WHERE expiration IS NULL "
        "AND tags LIKE '%\"expiration\"%'",
      );
      for (final f in rows) {
        final ts = Expiration.fromEvent(eventFromRow(f)).timestamp;
        if (ts != null) {
          _db.execute('UPDATE events SET expiration = ? WHERE id = ?', [
            ts,
            f['id'],
          ]);
        }
      }
      _db.execute('PRAGMA user_version = 2');
    }
    _purgeExpired();
  }

  /// On older databases, drops the old single-column indexes
  /// (replaced by composite ones) and backfills `event_tags`
  /// from the stored tag JSON, once (`user_version` 1). Only
  /// single-letter tags are indexed: those are the ones a
  /// `#x` filter can ask for. Runs in a transaction; on error
  /// it rolls back and rethrows.
  void migrateTags() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 1) return;
    _db.execute('DROP INDEX IF EXISTS idx_events_pubkey');
    _db.execute('DROP INDEX IF EXISTS idx_events_kind');
    final rows = _db.select('SELECT id, created_at, tags FROM events');
    _prepared.begin.execute();
    try {
      for (final f in rows) {
        _prepared.indexTags(f['id'] as String, f['created_at'] as int, [
          for (final t in jsonDecode(f['tags'] as String) as List)
            [for (final v in t as List) v.toString()],
        ]);
      }
      _db.execute('PRAGMA user_version = 1');
      _prepared.commit.execute();
    } catch (_) {
      _prepared.rollback.execute();
      rethrow;
    }
  }

  /// The expiration purge index as a partial index, once
  /// (`user_version` 8): almost every event has
  /// `expiration IS NULL`, and the full index still took
  /// an entry (and a dirtied B-tree page in every write
  /// batch's WAL) for each of them. The partial index
  /// only carries events that actually expire; every
  /// purge/probe query already says
  /// `expiration IS NOT NULL`, so the planner keeps
  /// using it (verified with EXPLAIN QUERY PLAN).
  void migratePartialExpirationIndex() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 8) return;
    _db.execute('''
      DROP INDEX IF EXISTS idx_events_expiration;
      CREATE INDEX idx_events_expiration
        ON events(expiration) WHERE expiration IS NOT NULL;
    ''');
    _db.execute('PRAGMA user_version = 8');
  }

  /// Backfills `event_tags.created_at` on databases from
  /// before that column existed (see [createEventTables]),
  /// once (`user_version` 3, after the 2 from
  /// [migrateExpiration] so it cannot mask that backfill).
  /// Only rows still at 0 are touched; if the process dies
  /// mid-way the version has not risen and it repeats on the
  /// next open.
  void migrateTagDates() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 3) return;
    _db.execute(
      'UPDATE event_tags SET created_at = e.created_at '
      'FROM events e WHERE e.id = event_tags.event_id '
      'AND event_tags.created_at = 0',
    );
    _db.execute('PRAGMA user_version = 3');
  }

  /// Composite indexes with `expiration` as last column, once
  /// (`user_version` 4). The NIP-40 condition sits in every
  /// query's WHERE so the purge can run in bounded batches;
  /// carrying `expiration` in the indexes keeps the
  /// kind/author/date walks covering instead of paying a row
  /// lookup per candidate.
  void migrateExpirationIndexes() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 4) return;
    _db.execute('''
      DROP INDEX IF EXISTS idx_events_pubkey_created;
      CREATE INDEX idx_events_pubkey_created
        ON events(pubkey, created_at DESC, id ASC, expiration);
      DROP INDEX IF EXISTS idx_events_kind_created;
      CREATE INDEX idx_events_kind_created
        ON events(kind, created_at DESC, id ASC, expiration);
      DROP INDEX IF EXISTS idx_events_created;
      CREATE INDEX idx_events_created
        ON events(created_at DESC, id ASC, expiration);
    ''');
    _db.execute('PRAGMA user_version = 4');
  }

  /// The pubkey index with `kind` as last column, once
  /// (`user_version` 6). Author queries probe `kind IN (...)`
  /// on every row of the author's range (REQ feeds and NIP-45
  /// COUNT alike); without `kind` in the index each probe paid
  /// a row lookup into the full event row, so counting one
  /// prolific author's notes cost milliseconds and a
  /// 100-author count made the planner walk the kind index
  /// probing pubkeys the same way. Carrying `kind` keeps both
  /// walks covering; the date order of the index is unchanged,
  /// so author feeds still cut at the LIMIT with no sort.
  void migratePubkeyKindIndex() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 6) return;
    _db.execute('''
      DROP INDEX IF EXISTS idx_events_pubkey_created;
      CREATE INDEX idx_events_pubkey_created
        ON events(pubkey, created_at DESC, id ASC, expiration, kind);
    ''');
    _db.execute('PRAGMA user_version = 6');
  }

  /// With [database] raw = true, backfills the `raw` column
  /// (pre-serialized event JSON) on databases from before
  /// it existed, once (`user_version` 5); with raw = false
  /// (the default) it clears any previously filled column
  /// instead and never backfills. One UPDATE in SQL with the same
  /// printf expression the insert uses
  /// ([storedEventJsonSql]), so backfilled bytes are
  /// identical to freshly inserted ones; only NULL rows are
  /// touched, and if the process dies mid-way the single
  /// statement rolls back and the version has not risen, so
  /// the next open repeats it. Rows an older binary inserts
  /// afterwards keep `raw` NULL and queries fall back to
  /// assembling them (sqlite_queries.dart).
  void migrateRaw({bool enabled = false}) {
    if (!enabled) {
      // [database] raw = false (the default): no backfill,
      // and a column filled by an earlier raw = true run is
      // cleared so it stops costing disk (the file space
      // itself is reclaimed only by a manual VACUUM).
      // user_version is left alone, so turning raw back on
      // later still backfills. The existence check keeps
      // the common already-clear open to one indexed probe
      // of the first row instead of a full-table UPDATE.
      final filled = _db
          .select('SELECT 1 FROM events WHERE raw IS NOT NULL LIMIT 1')
          .isNotEmpty;
      if (filled) _db.execute('UPDATE events SET raw = NULL');
      return;
    }
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 5) {
      // Already backfilled once; rows inserted while raw
      // was off (or by an older binary) are still NULL and
      // get filled now that it is on again.
      final missing = _db
          .select('SELECT 1 FROM events WHERE raw IS NULL LIMIT 1')
          .isNotEmpty;
      if (missing) {
        _db.execute(
          'UPDATE events SET raw = '
          'CAST($storedEventJsonSql AS BLOB) WHERE raw IS NULL',
        );
      }
      return;
    }
    _db.execute(
      'UPDATE events SET raw = '
      'CAST($storedEventJsonSql AS BLOB) WHERE raw IS NULL',
    );
    _db.execute('PRAGMA user_version = 5');
  }
}
