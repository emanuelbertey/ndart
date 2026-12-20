/// Real SQLite persistence (the sqlite3 package, FFI to
/// libsqlite3).
///
/// This class is a facade: the implementation lives in one
/// class per responsibility — [PreparedStatements]
/// (sqlite_prepared.dart), [SqliteSchema]
/// (sqlite_schema.dart), [SqliteStorage]
/// (sqlite_storage.dart), [SqliteDeletions]
/// (sqlite_deletions.dart), [SqliteQueries]
/// (sqlite_queries.dart) with [SearchWindow]
/// (search_window.dart), [SqliteCounts]
/// (sqlite_counts.dart) and [SqliteGates]
/// (sqlite_gates.dart) — and this class composes and
/// delegates to them, keeping the same public API.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'sqlite_deletions.dart';
import 'sqlite_queries.dart';
import 'sqlite_counts.dart';
import 'database_encryption.dart';
import 'database_vacuum.dart';
import 'sqlite_schema.dart';
import 'event.dart';
import 'event_row.dart';
import 'filter.dart';
import 'sqlite_storage.dart';
import 'sqlite_gates.dart';
import 'relay_config.dart';
import 'sqlite_pragmas.dart';
import 'sqlite_prepared.dart';
import 'cuckoo_filter.dart';
import 'search_window.dart';
import 'wal_checkpoint.dart';

/// SQLite-backed event store. Open it with
/// [SqliteStore.open] and hand it to `RelayNostr`.
///
/// Constructor from an already open [Database];
/// [config] defaults to the current relay configuration.
/// Most callers should use [SqliteStore.open] instead.
class SqliteStore {
  SqliteStore(this._db,
      [RelayConfig? config,
      this.databasePath,
      this.databaseEncrypted = false,
      this.readOnly = false])
      : config = config ?? RelayConfig.current,
        _prepared = PreparedStatements(_db, config ?? RelayConfig.current) {
    _gates = SqliteGates(_prepared, privateEvents: this.config.privateEvents);
    _deletions = SqliteDeletions(_prepared);
    _storage = SqliteStorage(_db, _prepared, _deletions);
    // A read-only store (WS worker isolate, ws_workers.dart)
    // never purges: expiration is filtered in SQL and the
    // physical purge stays with the single writer.
    final purge = readOnly
        ? ([int? now, int? limit, int? knownTotalChanges]) => 0
        : _deletions.purgeExpired;
    _queries = SqliteQueries(
        _prepared, _gates, SearchWindow(_prepared), purge, config);
    _counts = SqliteCounts(_prepared, _gates, purge, config);
  }

  /// True when this store sits on a read-only connection
  /// (a WS worker isolate): queries, counts and gates run
  /// as usual, writes are refused. The single writer is
  /// the main isolate.
  final bool readOnly;

  final Database _db;

  /// File this store was opened from, or null when built
  /// over an already open [Database] (tests, in-memory).
  /// The reader isolate pool (reader_pool.dart) opens its
  /// own read-only connections to this path; without a
  /// path it stays off and queries run on the main
  /// isolate, as before.
  final String? databasePath;

  /// True when the file is encrypted at rest. Reader
  /// isolates would each need the passphrase, which is
  /// deliberately not copied into them, so an encrypted
  /// database keeps its queries on the main isolate.
  final bool databaseEncrypted;

  /// RAM budget (RELAY_RAM_MB) of this store: it
  /// scales the statement/count caches and SQLite cache_size.
  final RelayConfig config;
  final PreparedStatements _prepared;
  late final SqliteGates _gates;
  late final SqliteDeletions _deletions;
  late final SqliteStorage _storage;
  late final SqliteQueries _queries;
  late final SqliteCounts _counts;

  /// Deferred search indexing (relay_config.dart
  /// ftsFlushSeconds): one-shot timer armed by the first
  /// queued write of a window; null when no flush is due.
  Timer? _ftsTimer;

  /// Background WAL checkpointer (wal_checkpoint.dart),
  /// started by [startWalCheckpointer] -- the relay
  /// binary calls it; a store nobody starts it on simply
  /// checkpoints at the raised autocheckpoint threshold
  /// on the writer, as before but coalesced.
  WalCheckpointer? _checkpointer;
  bool _checkpointerStarting = false;

  /// Starts the background WAL checkpoint isolate for
  /// this store's file (wal_checkpoint.dart): PASSIVE
  /// checkpoints off the writer once the WAL passes
  /// `[database] wal_checkpoint_mb`. No-op for a
  /// read-only, in-memory or encrypted store (the
  /// passphrase is never copied into another isolate)
  /// and when the threshold is 0. Call once, after open;
  /// [close] stops it.
  void startWalCheckpointer() {
    final path = databasePath;
    if (readOnly ||
        databaseEncrypted ||
        path == null ||
        config.walCheckpointMb <= 0 ||
        _checkpointer != null ||
        _checkpointerStarting) {
      return;
    }
    _checkpointerStarting = true;
    WalCheckpointer.start(path, config.walCheckpointMb * 1024 * 1024)
        .then<void>((c) => _checkpointer = c)
        .catchError((_) {})
        .whenComplete(() => _checkpointerStarting = false);
  }

  /// True when that id is already stored with that
  /// same signature, so re-verifying Schnorr on every
  /// re-publication would be repeated work (relays receive
  /// the same event from many clients). Only the signature
  /// check is skipped; every other rule (bans, expiration,
  /// protected events, deletions) still applies, in order.
  /// A different signature for the same id never takes this
  /// shortcut and is verified as usual. Measured with
  /// an external bench (10 connections x 50
  /// duplicates): 699 duplicates/s re-verifying, 4,340/s
  /// with the shortcut.
  // Cuckoo filter of stored event ids (cuckoo_filter.dart),
  // built lazily from the table on first duplicate check
  // and kept current on save. No match means the id is
  // definitely not stored, so the duplicate checks below
  // skip SQLite entirely for new events; a match verifies
  // in SQLite as before, so a false positive never rejects
  // or shortcuts a new event. Deletions do not remove from
  // the filter: a stale match only costs the exact check.
  // If it saturates, mightContain answers true for all and
  // behavior is exactly the pre-filter one.
  CuckooFilter? _knownIds;

  CuckooFilter _ids() {
    final existing = _knownIds;
    if (existing != null) return existing;
    final filter = CuckooFilter(bytesBudget: config.cuckooBytes);
    for (final row in _db.select('SELECT id FROM events')) {
      filter.add(row['id'] as String);
    }
    return _knownIds = filter;
  }

  /// Records [id] in the known-ids cuckoo copy without a
  /// database write: a WS worker isolate learns of new
  /// events from the main isolate's broadcast announce
  /// and keeps its copy current the same way (the copy
  /// only ever skips work on a definite miss; a match
  /// still verifies in SQLite).
  void noteKnownId(String id) => _knownIds?.add(id);

  bool alreadyStoredWithSignature(String id, String sig) =>
      _ids().mightContain(id) &&
      _prepared.existsWithSignature.select([id, sig]).isNotEmpty;

  /// True when [e] is exactly the event already stored
  /// under that id: same pubkey, created_at, kind, tags,
  /// content and sig, compared field by field against the
  /// row. It already passed hash, signature and shape
  /// validators when it entered, so the handler may skip
  /// all three (validateWithoutSignature serializes and
  /// hashes the whole event: 1.9 ms with 1,500 tags and
  /// 40 KB of content, and the shape-validator chain
  /// another 1.4 ms scanning the tags, measured on the
  /// main thread; an external bench).
  /// State- or time-dependent rules (bans, expiration,
  /// protected events, deletions, groups) still apply, in
  /// order. A stored id with any field different never
  /// takes this shortcut: it goes through full validation,
  /// where the hash does not match and it is rejected.
  bool isExactDuplicate(Event e) {
    if (!_ids().mightContain(e.id)) return false;
    final rows = _prepared.rowById.select([e.id]);
    if (rows.isEmpty) return false;
    final f = rows.first;
    if (f['pubkey'] != e.pubkey ||
        f['created_at'] != e.createdAt ||
        f['kind'] != e.kind ||
        f['sig'] != e.sig ||
        f['content'] != e.content) {
      return false;
    }
    // In-place scan of the stored column first (event_row.dart):
    // jsonDecode built every stored tag list and string just to
    // compare them, on every re-published event. Anything that
    // is not an array of string arrays falls through to the
    // generic comparison below, unchanged.
    final scanned = storedTagsEqual(f['tags'] as String, e.tags);
    if (scanned != null) return scanned;
    final storedTags = jsonDecode(f['tags'] as String) as List;
    if (storedTags.length != e.tags.length) return false;
    for (var i = 0; i < storedTags.length; i++) {
      final a = storedTags[i] as List;
      final b = e.tags[i];
      if (a.length != b.length) return false;
      for (var j = 0; j < a.length; j++) {
        if (a[j] != b[j]) return false;
      }
    }
    return true;
  }

  /// Direct database access for management code
  /// (NIP-43/62/86 tables live in the same database).
  Database get db => _db;

  /// The prepared-statement cache, for callers outside the
  /// store whose SQL shapes repeat (group/access lookups):
  /// `db.select` re-parses the SQL on every call. Measured
  /// AOT, same binary, alternating rounds
  /// (external bench, in-memory DB, 5,100
  /// events): MAX(created_at) ~8.9 -> ~3.6 us, previous
  /// prefix ~6.4 -> ~3.0 us and the two hidden-group id
  /// selects ~121 -> ~105 us. Same SQL, same rows.
  PreparedStatements get prepared => _prepared;

  /// Opens (creating it if needed) the SQLite database at
  /// [path], applies the speed pragmas, creates
  /// the event tables and runs the schema migrations in
  /// user_version order before returning the store.
  ///
  /// The database stays plaintext, exactly as before;
  /// opening an encrypted file this way fails with
  /// [DatabaseEncryptionException] instead of a raw SQLite
  /// error. For an encrypted database use
  /// [SqliteStore.openEncrypted].
  factory SqliteStore.open(String path, [RelayConfig? config]) =>
      SqliteStore._open(path, config, null, false);

  /// Opens the database at [path] encrypted at rest with
  /// ChaCha20-Poly1305 (see [DatabaseEncryption]): a new
  /// file is created encrypted, an already encrypted file
  /// needs the same passphrase, and an existing plaintext
  /// file is refused unless [migratePlaintextDatabase] is
  /// true, in which case it is encrypted in place first,
  /// keeping its events. A wrong passphrase fails with
  /// [DatabaseEncryptionException]. Nothing is ever deleted
  /// on failure.
  factory SqliteStore.openEncrypted(
    String path,
    DatabaseEncryption encryption, {
    RelayConfig? config,
    bool migratePlaintextDatabase = false,
  }) =>
      SqliteStore._open(path, config, encryption, migratePlaintextDatabase);

  factory SqliteStore._open(String path, RelayConfig? config,
      DatabaseEncryption? encryption, bool migratePlaintextDatabase) {
    if (encryption != null && isPlaintextDatabaseFile(path)) {
      if (!migratePlaintextDatabase) {
        throw DatabaseEncryptionException(
            '$path is a plaintext database but encryption is '
            'on; encrypt it in place first '
            '(migratePlaintextDatabase: true, or the '
            '--migrate-plaintext-database flag), or start '
            'with a new file');
      }
      migratePlaintextDatabaseFile(path, encryption);
    }
    final db = sqlite3.open(path);
    try {
      if (encryption != null) applyDatabaseEncryption(db, encryption);
      // Read the schema once before writing anything: an
      // encrypted file opened without its key (or a corrupt
      // file) fails here with a clear error, untouched.
      db.select('SELECT count(*) FROM sqlite_master');
    } on SqliteException {
      db.close();
      throw DatabaseEncryptionException(
          'cannot open $path: it is encrypted (pass the '
          'DatabaseEncryption key) or it is not a SQLite '
          'database');
    } catch (_) {
      db.close();
      rethrow;
    }
    applySpeedPragmas(db, config);
    createEventTables(db);
    final store = SqliteStore(db, config, path, encryption != null);
    final schema =
        SqliteSchema(db, store._prepared, store._deletions.purgeExpired);
    // Order by user_version: tags is 1 and expiration is 2;
    // reversed, 2 would cover up the tag backfill of an old
    // database that has not done it yet.
    schema.migrateTags();
    schema.migrateExpiration();
    schema.migrateTagDates();
    schema.migrateExpirationIndexes();
    schema.migrateRaw(enabled: store.config.databaseRaw);
    schema.migratePubkeyKindIndex();
    schema.migrateSearch();
    schema.migratePartialExpirationIndex();
    // Indexing queued by a previous run that died before
    // its flush: the queue persisted in the database, so
    // it lands now instead of waiting for a new write.
    store.flushSearchIndex();
    // One-shot [database] vacuum = true: rebuild the file
    // once (after migrations, so pages they freed are
    // reclaimed too), then flip the flag back to false in
    // relay.toml. See database_vacuum.dart.
    runStartupVacuum(db, store.config, path);
    return store;
  }

  /// NIP-40: deletes already-expired events from SQLite
  /// and returns how many were removed. With [limit], at
  /// most that batch (queries purge this way, in
  /// expiredPurgeBatch batches, filtering expiration in
  /// SQL meanwhile); without [limit], all of them.
  int purgeExpired([int? nowSeconds, int? limit]) =>
      readOnly ? 0 : _deletions.purgeExpired(nowSeconds, limit);

  /// True when the event was stored, false when it
  /// already existed or a newer replaceable/addressable
  /// event superseded it (NIP-01).
  bool save(Event e) {
    if (readOnly) throw StateError('read-only store cannot save');
    final stored = _storage.save(e);
    if (stored) {
      _knownIds?.add(e.id);
      _scheduleFtsFlush();
    }
    return stored;
  }

  /// Stores [events] in one transaction (the write batch,
  /// write_batch.dart): per-event stored flags and SQL
  /// errors, same rules as [save]. Throws only when the
  /// transaction itself fails, storing nothing.
  ({List<bool> stored, List<Object?> errors}) saveBatch(List<Event> events) {
    if (readOnly) throw StateError('read-only store cannot save');
    final result = _storage.saveBatch(events);
    var anyStored = false;
    for (var i = 0; i < events.length; i++) {
      if (result.stored[i]) {
        _knownIds?.add(events[i].id);
        anyStored = true;
      }
    }
    if (anyStored) _scheduleFtsFlush();
    return result;
  }

  /// NIP-09: true when the author already asked
  /// for this event to be deleted.
  bool isDeleted(Event e) => _deletions.isDeleted(e);

  /// Applies a kind 5 deletion request (NIP-09).
  /// Returns null when applied, or the reason when not.
  String? applyDeletion(Event e) =>
      readOnly ? 'error: read-only' : _deletions.applyDeletion(e);

  /// NIP-62: deletes everything by [pubkey] up to
  /// [until], plus kind 1059 gift wraps p-tagging it.
  /// Returns how many events were removed.
  int applyVanish(String pubkey, int until) =>
      readOnly ? 0 : _deletions.applyVanish(pubkey, until);

  /// Queries events by [filters], entirely in SQL (see
  /// sqlite_queries.dart).
  /// [authenticated] holds pubkeys authenticated on the
  /// connection; [hideGroups] and [hideGroupMetadata]
  /// hide group content/metadata the caller may not see.
  List<Event> query(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _queries.query(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// Like [query], plus the NIP-67 `more` hint
  /// telling whether more matching events exist.
  ({List<Event> events, bool? hasMore}) queryWithMore(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _queries.queryWithMore(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// Like [queryWithMore], but each event comes
  /// back as JSON text assembled by SQLite itself.
  ({List<String> texts, bool? hasMore}) queryTextsWithMore(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _queries.queryTextsWithMore(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// Like [queryTextsWithMore], but ids and JSON bytes
  /// together in one query (see sqlite_queries.dart for
  /// when the handler may take it). Never mutate the
  /// returned events list: a hot-cache hit shares the
  /// cache's own list.
  ({List<({String id, Uint8List bytes})> events, bool? hasMore})
      queryBytesWithMore(List<Filter> filters,
              {Set<String> authenticated = const {},
              Set<String> hideGroups = const {},
              Set<String> hideGroupMetadata = const {}}) =>
          _queries.queryBytesWithMore(filters,
              authenticated: authenticated,
              hideGroups: hideGroups,
              hideGroupMetadata: hideGroupMetadata);

  /// Hot-cache lookup split from [queryBytesWithMore]
  /// (sqlite_queries.dart): the REQ path checks the cache
  /// on the main isolate and only dispatches a miss to a
  /// reader isolate.
  ({
    Object key,
    (int, int) generation,
    bool admit,
    ({List<({String id, Uint8List bytes})> events, bool? hasMore})? hit
  }) queryBytesCacheLookup(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _queries.queryBytesCacheLookup(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// The cold half of [queryBytesWithMore] without the
  /// hot cache (sqlite_queries.dart), for callers that
  /// already did the lookup.
  ({
    List<({String id, Uint8List bytes})> events,
    bool? hasMore,
    int? minExpiration
  }) queryBytesCold(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {},
          (int, int)? knownGeneration,
          bool trackExpiration = true}) =>
      _queries.queryBytesCold(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata,
          knownGeneration: knownGeneration,
          trackExpiration: trackExpiration);

  /// Stores a cold reply in the hot cache under the
  /// database generation from the lookup
  /// (sqlite_queries.dart).
  void queryBytesCacheStore(
          Object key,
          (int, int) generation,
          List<({String id, Uint8List bytes})> events,
          bool? hasMore,
          int? minExpiration,
          {bool recheckGeneration = false,
          bool admit = true}) =>
      _queries.queryBytesCacheStore(
          key, generation, events, hasMore, minExpiration,
          recheckGeneration: recheckGeneration, admit: admit);

  /// Which of [ids] still exist and have not expired.
  Set<String> liveIds(List<String> ids) => _queries.liveIds(ids);

  /// Like [queryTextsWithMore], but only ids.
  ({List<String> ids, bool? hasMore}) queryIdsWithMore(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _queries.queryIdsWithMore(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// JSON text of each event in [ids], keyed by id.
  Map<String, String> textsByIds(List<String> ids) => _queries.textsByIds(ids);

  /// Like [textsByIds] but as UTF-8 bytes built by SQLite,
  /// to send without re-encoding (see sqlite_queries.dart).
  Map<String, Uint8List> bytesByIds(List<String> ids) =>
      _queries.bytesByIds(ids);

  /// NIP-45: exact count of events matching [filters],
  /// with the same visibility rules as [query].
  int count(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _counts.count(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// The count cache's still-valid answer for [filters],
  /// or null on a miss (see sqlite_counts.dart): checked
  /// before a count is dispatched to a reader isolate.
  int? cachedCount(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _counts.cachedCount(filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// NIP-67 `auth` hint: is anything matching
  /// [filters] hidden because the client is not authenticated?
  bool hasAuthHidden(List<Filter> filters,
          {Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _counts.hasAuthHidden(filters,
          hideGroups: hideGroups, hideGroupMetadata: hideGroupMetadata);

  /// (created_at, id) records matching [filter],
  /// capped at [limit], for NIP-77 negentropy sync.
  List<(int, String)> records(Filter filter,
          {required int limit,
          Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      _counts.records(filter,
          limit: limit,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata);

  /// Total number of events currently stored.
  int get totalCount => _counts.totalCount;

  /// Runs PRAGMA optimize, closes the prepared
  /// statements and then the database. Do not use the store
  /// afterwards.
  /// Arms the deferred search-index flush: immediate
  /// when `fts_flush_seconds = 0` or the pending cap is
  /// reached, otherwise one timer for the window (the
  /// first queued write starts it, later writes in the
  /// window do not push it back, so the freshness bound
  /// is the configured seconds).
  void _scheduleFtsFlush() {
    if (readOnly) return;
    if (config.ftsFlushSeconds <= 0) {
      flushSearchIndex();
      return;
    }
    final pending = _db
        .select('SELECT count(*) FROM fts_pending')
        .first
        .values
        .first as int;
    if (pending >= config.ftsFlushMax) {
      flushSearchIndex();
      return;
    }
    _ftsTimer ??= Timer(Duration(seconds: config.ftsFlushSeconds), () {
      _ftsTimer = null;
      flushSearchIndex();
    });
  }

  /// Feeds every queued rowid to the FTS index in one
  /// transaction and clears the queue. Events deleted
  /// while pending are gone from `events`, so the join
  /// skips them. Safe to call anytime on the writer;
  /// a read-only store (worker) never flushes.
  void flushSearchIndex() {
    if (readOnly) return;
    _ftsTimer?.cancel();
    _ftsTimer = null;
    _db.execute('BEGIN');
    try {
      _db.execute(
          'INSERT INTO events_fts(rowid, content) '
          'SELECT e.rowid, e.content FROM fts_pending p '
          'JOIN events e ON e.rowid = p.rowid '
          'WHERE e.kind NOT IN (4, 13, 1059, 78, 30078, 31234, 1234, 10013)');
      _db.execute('DELETE FROM fts_pending');
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() {
    // Stop the background checkpointer first, then
    // checkpoint whatever WAL is left on this connection
    // so a clean shutdown leaves a single file.
    _checkpointer?.stop();
    _checkpointer = null;
    // Pending search indexing lands before the file
    // closes, so a clean shutdown leaves nothing queued.
    if (!readOnly) flushSearchIndex();
    if (!readOnly && databasePath != null) {
      try {
        _db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      } catch (_) {
        // A reader may still hold the WAL; closing the
        // last connection checkpoints anyway.
      }
    }
    // PRAGMA optimize: a bounded ANALYZE if worthwhile, so
    // the planner has statistics (sqlite.org/pragma.html).
    // It writes statistics, so a read-only store skips it.
    if (!readOnly) _db.execute('PRAGMA optimize');
    _prepared.close();
    _db.close();
  }
}
