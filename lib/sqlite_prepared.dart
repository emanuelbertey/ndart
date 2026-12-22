/// Prepared SQLite statements and bounded caches for the store:
/// the hot path prepares once and reuses (persistent).
library;

import 'package:sqlite3/sqlite3.dart';

import 'cache_lru.dart';
import 'event_row.dart';
import 'relay_config.dart';

/// Prepared statements and bounded caches owned by the store.
///
/// Each statement is prepared lazily on first use and then
/// reused; the two caches (SELECT shapes and tag INSERTs by
/// tag count) are byte-budgeted with LRU eviction so varied
/// client input cannot grow them without limit.
class PreparedStatements {
  /// Creates the holder over an open database; [config]
  /// defaults to the relay's current configuration.
  PreparedStatements(this._db, [RelayConfig? config])
    : config = config ?? RelayConfig.current;

  final Database _db;

  /// Configuration: the preparadas_mb cache setting is these
  /// caches' own budget (half for SELECTs, half for tag
  /// INSERTs), with LRU eviction by estimated bytes.
  final RelayConfig config;

  // Prepared statements for the hot path (sqlite3 package:
  // prepare once, execute with parameters; persistent = reuse).
  PreparedStatement? _stmtInsert;
  PreparedStatement? _stmtExists;
  PreparedStatement? _stmtExistsWithSignature;
  PreparedStatement? _stmtRowById;
  PreparedStatement? _stmtDeletionById;
  PreparedStatement? _stmtDeletionByCoordinate;
  PreparedStatement? _stmtBegin;
  PreparedStatement? _stmtCommit;
  PreparedStatement? _stmtRollback;
  PreparedStatement? _stmtSavepoint;
  PreparedStatement? _stmtReleaseSavepoint;
  PreparedStatement? _stmtRollbackSavepoint;
  PreparedStatement? _stmtDeleteTags;
  PreparedStatement? _stmtDeleteEvent;
  PreparedStatement? _stmtDataVersion;

  /// The database generation the result caches validate
  /// against: (total_changes, data_version). total_changes
  /// counts every write on this connection and data_version
  /// changes when another connection writes, so any write
  /// anywhere invalidates a cached reply or count. Every
  /// hot-cache hit, cold lookup and count pays this read,
  /// and it was most of a hit (~6.0 of ~12.5 us for a
  /// repeated latest_1 in process, 13,000 events): one
  /// combined SELECT through the pragma table-valued
  /// function measured ~6.0 us, while the same two values
  /// from two prepared statements -- total_changes
  /// first, then `PRAGMA data_version` -- measured ~4.9
  /// (interleaved rounds in one AOT binary,
  /// .tmp/bench_gen3.dart; the pragma table-valued
  /// function and a UNION ALL shape were both slower, and
  /// reading the pragma first gave the gain back). The
  /// values are read through `select().rows` instead of
  /// a cursor: one row each, and the cursor path builds
  /// an iterator, a column-name index and an unmodifiable
  /// row copy per statement on top of the same steps
  /// (~4.84 -> ~4.00 us for the pair, total_changes
  /// alone ~1.00 -> ~0.69, interleaved variants in one
  /// AOT binary, .tmp/bench_gen_reset.dart; an explicit
  /// reset instead of exhausting the cursor measured
  /// between the two, and the combined SELECT stayed
  /// slower in every shape). `select()` steps to done
  /// and resets the statement itself, so no read
  /// snapshot survives into the next BEGIN IMMEDIATE,
  /// exactly as exhausting the cursor behaved. Same
  /// two values, same invalidation: both reads happen
  /// before the reply is computed or served, so a write
  /// from another connection landing between them either
  /// moves data_version (the cached entry no longer
  /// matches) or lands after both reads and makes the
  /// stored entry unmatchable, exactly as with the single
  /// SELECT.
  (int, int) generation() {
    final changes = totalChanges();
    final stmt = _stmtDataVersion ??= _db.prepare(
      'PRAGMA data_version',
      persistent: true,
    );
    return (changes, stmt.select().rows.first.first as int);
  }

  PreparedStatement? _stmtTotalChanges;

  /// Writes on this connection so far (`total_changes()`),
  /// read through a prepared statement's `select().rows`
  /// (see [generation] for why not a cursor): the per-query
  /// expiration purge validates its remembered earliest
  /// expiration against it (sqlite_deletions.dart), which
  /// is far cheaper than probing the expiration index on
  /// every cold query (~1.3 against ~12.7 us under load,
  /// .tmp/bench_purge.dart; the combined generation read
  /// above pays the data_version pragma on top).
  int totalChanges() {
    final stmt = _stmtTotalChanges ??= _db.prepare(
      'SELECT total_changes()',
      persistent: true,
    );
    return stmt.select().rows.first.first as int;
  }

  // Prepared BEGIN/COMMIT/ROLLBACK: `save` ran them with
  // `_db.execute`, which re-parses the SQL on every new
  // event (~1.4 µs the empty pair). With the tag INSERT
  // cached by count (below), transaction+2 tags drops
  // from ~44 to ~38 µs (external bench,
  // alternating rounds).
  /// Prepared BEGIN IMMEDIATE, reused instead of re-parsing
  /// the SQL on every stored event.
  PreparedStatement get begin =>
      _stmtBegin ??= _db.prepare('BEGIN IMMEDIATE', persistent: true);

  /// Prepared COMMIT, reused on the hot path.
  PreparedStatement get commit =>
      _stmtCommit ??= _db.prepare('COMMIT', persistent: true);

  /// Prepared ROLLBACK, reused on the hot path.
  PreparedStatement get rollback =>
      _stmtRollback ??= _db.prepare('ROLLBACK', persistent: true);

  /// Prepared SAVEPOINT around one event inside a write
  /// batch (sqlite_storage.dart saveBatch): one event
  /// failing at the SQL level rolls back to here and the
  /// rest of the batch still commits.
  PreparedStatement get savepoint =>
      _stmtSavepoint ??= _db.prepare('SAVEPOINT ndart_event', persistent: true);

  /// Prepared RELEASE of the per-event savepoint.
  PreparedStatement get releaseSavepoint => _stmtReleaseSavepoint ??= _db
      .prepare('RELEASE ndart_event', persistent: true);

  /// Prepared ROLLBACK TO the per-event savepoint.
  PreparedStatement get rollbackSavepoint => _stmtRollbackSavepoint ??= _db
      .prepare('ROLLBACK TO ndart_event', persistent: true);

  /// Prepared INSERT of one row into the events table. With
  /// [database] raw = true it binds fifteen parameters: the
  /// eight columns plus the seven the `raw` expression
  /// repeats; with raw = false (the default) only the eight
  /// columns and `raw` stays NULL. `raw` is the event
  /// JSON pre-serialized once here, by the same SQL
  /// printf that used to run per REQ query
  /// ([storedEventJsonSql], over a one-row SELECT so the
  /// expression can name the columns), so replies read the
  /// stored bytes instead of assembling them every time.
  /// The trade is disk: the JSON duplicates tags/content/sig
  /// (roughly doubling the events table) for the reply
  /// pipeline measured in the marcas bench: latest_100
  /// ~456 -> ~343 µs, latest_500 ~3,468 -> ~2,850 µs and
  /// tag ~521 -> ~413 µs in process, at ~2% slower bulk
  /// ingest (the assembly moves from every reply to the
  /// single insert).
  PreparedStatement get insert => _stmtInsert ??= _db.prepare(
    config.databaseRaw
        ? 'INSERT INTO events '
              '(id, pubkey, created_at, kind, tags, content, sig, expiration, raw) '
              'SELECT ?, ?, ?, ?, ?, ?, ?, ?, '
              'CAST($storedEventJsonSql AS BLOB) '
              'FROM (SELECT ? AS id, ? AS pubkey, ? AS created_at, ? AS kind, '
              '? AS tags, ? AS content, ? AS sig) AS events'
        // [database] raw = false (the default): no
        // pre-serialized copy is stored; replies assemble
        // the JSON per query (sqlite_queries.dart).
        : 'INSERT INTO events '
              '(id, pubkey, created_at, kind, tags, content, sig, expiration, raw) '
              'VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)',
    persistent: true,
  );

  /// Prepared existence check of an event id.
  PreparedStatement get exists => _stmtExists ??= _db.prepare(
    'SELECT 1 FROM events WHERE id = ?',
    persistent: true,
  );

  /// Prepared existence check of an event id together with
  /// its signature.
  PreparedStatement get existsWithSignature =>
      _stmtExistsWithSignature ??= _db.prepare(
        'SELECT 1 FROM events WHERE id = ? AND sig = ?',
        persistent: true,
      );

  /// Full row by id, to compare an exact duplicate field by
  /// field.
  PreparedStatement get rowById => _stmtRowById ??= _db.prepare(
    'SELECT pubkey, created_at, kind, tags, content, sig '
    'FROM events WHERE id = ?',
    persistent: true,
  );

  /// Prepared check for a deletion tombstone by event id and
  /// author.
  PreparedStatement get deletionById => _stmtDeletionById ??= _db.prepare(
    'SELECT 1 FROM borrados_id WHERE id = ? AND pubkey = ?',
    persistent: true,
  );

  /// Prepared lookup of a coordinate deletion tombstone's
  /// cutoff time by kind, author and d value.
  PreparedStatement get deletionByCoordinate =>
      _stmtDeletionByCoordinate ??= _db.prepare(
        'SELECT hasta FROM borrados_coord '
        'WHERE kind = ? AND pubkey = ? AND d = ?',
        persistent: true,
      );

  // Cache of prepared SELECTs keyed by SQL text: the query
  // shape repeats across REQs, and re-parsing cost about
  // 9 microseconds each. Bounded by its half of the budget
  // with LRU eviction; all access is synchronous in one
  // isolate, so reuse never interleaves with a running query.
  late final _preparedSelects = CacheLruBytes<String, PreparedStatement>(
    byteBudget: config.preparedBytes ~/ 2,
    estimateBytes: (sql, _) => sql.length + 1024,
  );

  PreparedStatement _cached(String sql) {
    var stmt = _preparedSelects[sql];
    if (stmt == null) {
      stmt = _db.prepare(sql, persistent: true);
      for (final (_, evicted) in _preparedSelects.save(sql, stmt)) {
        evicted.close();
      }
    }
    return stmt;
  }

  /// Runs [sql] with [params] through the prepared-SELECT
  /// cache, preparing and caching it on first sight and
  /// closing any statement the cache evicts.
  ResultSet selectPrepared(String sql, List<Object?> params) =>
      _cached(sql).select(params);

  /// The cached prepared statement for [sql], for stepping
  /// a cursor row by row instead of materializing a whole
  /// [ResultSet] (records for negentropy). The caller
  /// resets it before returning, stepped or not, so no
  /// cursor holds a read snapshot into the next query;
  /// access is synchronous in one isolate, so the cursor
  /// never interleaves with another use of the statement.
  PreparedStatement statementFor(String sql) => _cached(sql);

  // Bounded rarity counts (driver_tag.dart) by hash of
  // (SQL, params), each tagged with the database
  // generation it was counted under: a tag query's rest
  // estimate walks up to restCountCap + 1 index entries
  // (~55 us for kinds[1] at the 1025 cap, 2,000 events in
  // process, .tmp/bench_tagdiag.dart) and it runs on
  // every cold tag query, varied until or not, while the
  // estimate only depends on the database state and the
  // filter's kinds/authors/gate. Any write moves the
  // generation (see [generation]) and the next count
  // recounts; a write landing between the generation
  // read and the count stores the fresh count under the
  // old generation, which no later lookup can match, as
  // with the hot cache. The key is a hash, not the
  // parameters themselves (an authors list can hold
  // hundreds of pubkeys): a collision serves another
  // filter's estimate, which only picks the other query
  // path -- both paths return the same rows, the count
  // is a heuristic, never a result. Bounded by entry
  // count, cleared whole when full.
  final _boundedCounts = <int, ((int, int), int)>{};

  /// First column of the first row of [sql] (a bounded
  /// `count(*)`), cached under the database [generation]
  /// -- read here when the caller does not already hold
  /// it from its hot-cache lookup.
  int boundedCount(String sql, List<Object?> params, {(int, int)? generation}) {
    final gen = generation ?? this.generation();
    final key = Object.hash(sql, Object.hashAll(params));
    final hit = _boundedCounts[key];
    if (hit != null && hit.$1 == gen) return hit.$2;
    final count = selectPrepared(sql, params).first.columnAt(0) as int;
    if (_boundedCounts.length >= 128) _boundedCounts.clear();
    _boundedCounts[key] = (gen, count);
    return count;
  }

  // Tag-value overlap peeks (sqlite_queries.dart) by
  // (letter, first value, second value), tagged with the
  // generation counted under like the bounded counts
  // above: how many of the second value's newest eight
  // events also carry the first, which decides whether
  // the tag branch merge excludes duplicate heads or
  // steps them. A heuristic only -- both merges answer
  // the same rows -- so a stale peek under a generation
  // a write already passed can never match a later
  // lookup, exactly as with the counts. Its own cache
  // keyed by the three short strings instead of
  // boundedCount's hash of the whole SQL text: the
  // disjoint feed that gains nothing from the peek paid
  // ~5 us a query for that hash (.tmp/bench_tagoverlap
  // .dart, before/after AOT binaries alternated).
  // Bounded by entry count, cleared whole when full.
  final _tagOverlaps = <(String, String, String), ((int, int), int)>{};

  /// Of the newest eight events carrying tag [second]
  /// under [name], how many also carry [first], cached
  /// under [generation].
  int tagValueOverlap(
    String name,
    String first,
    String second, {
    required (int, int) generation,
  }) {
    final key = (name, first, second);
    final hit = _tagOverlaps[key];
    if (hit != null && hit.$1 == generation) return hit.$2;
    final count =
        selectPrepared(
              'SELECT count(*) AS c FROM (SELECT event_id '
              'FROM event_tags WHERE name = ? AND value = ? '
              'ORDER BY created_at DESC, event_id ASC LIMIT 8) a '
              'JOIN event_tags b ON b.event_id = a.event_id '
              'AND b.name = ? AND b.value = ?',
              [name, second, name, first],
            ).first.columnAt(0)
            as int;
    if (_tagOverlaps.length >= 128) _tagOverlaps.clear();
    _tagOverlaps[key] = (generation, count);
    return count;
  }

  /// Executes [sql] with [params] through the same cache as
  /// [selectPrepared]: the deletion path's batched DELETE and
  /// tombstone INSERT shapes repeat across kind 5 requests,
  /// and `_db.execute` re-parsed them every time. Measured
  /// AOT, same binary, alternating rounds
  /// (external bench, in-memory DB, 5,050
  /// events): existing-ids IN(10) ~39 -> ~32 us, IN(500)
  /// ~1,388 -> ~948 us, tombstones 10 ~25 -> ~14 us and
  /// 500 ~1,164 -> ~934 us, deleteEvents 10 ~186 -> ~146 us,
  /// coordinate d IN(10) ~194 -> ~149 us, vanish select
  /// ~19 -> ~4.7 us. Same SQL, same rows, same transaction.
  void executePrepared(String sql, List<Object?> params) =>
      _cached(sql).execute(params);

  // One prepared statement per branch slot for the lazy
  // k-way branch merge (sqlite_queries.dart): the branches
  // of one query share their SQL text (the kind or tag
  // value is a parameter) but each needs its own statement,
  // because their cursors advance interleaved and one
  // statement holds one cursor. Keyed by SQL text like the
  // SELECT cache, the list grows to the widest branch count
  // seen for that shape and is reused whole; bounded by an
  // eighth of the budget (branch shapes are few: kind/tag
  // by gate and column variants) with the evicted lists
  // closed. Eviction only happens while acquiring a list,
  // never while its cursors run: acquisition and merge are
  // synchronous in one isolate.
  late final _branchSelects = CacheLruBytes<String, List<PreparedStatement>>(
    byteBudget: config.preparedBytes ~/ 8,
    estimateBytes: (sql, list) => sql.length + list.length * 1024 + 64,
  );

  /// At least [count] prepared statements for [sql], one per
  /// branch slot, from the branch cache above. The caller
  /// resets each statement it stepped before returning, so
  /// the next merge starts clean.
  List<PreparedStatement> branchStatements(String sql, int count) {
    var list = _branchSelects[sql];
    if (list == null) {
      list = <PreparedStatement>[];
      for (final (_, evicted) in _branchSelects.save(sql, list)) {
        if (!identical(evicted, list)) {
          for (final stmt in evicted) {
            stmt.close();
          }
        }
      }
    }
    if (list.length < count) {
      while (list.length < count) {
        list.add(_db.prepare(sql, persistent: true));
      }
      // Re-save so the byte estimate covers the grown list;
      // the evicted are other shapes, never this list.
      for (final (_, evicted) in _branchSelects.save(sql, list)) {
        if (!identical(evicted, list)) {
          for (final stmt in evicted) {
            stmt.close();
          }
        }
      }
    }
    return list;
  }

  // Tag INSERT prepared per useful-tag count: the shape
  // repeats across events (2-5 typical tags) and building
  // + parsing the multi-row per event cost ~4-5 µs of the
  // ~257 µs of storing a new one. Cache bounded like the
  // SELECT one: varying the count cannot grow it unbounded.
  late final _tagInsertsByCount = CacheLruBytes<int, PreparedStatement>(
    byteBudget: config.preparedBytes ~/ 2,
    estimateBytes: (count, _) => 512 + count * 16,
  );

  /// Indexes the single-letter tags of an event into
  /// event_tags, deduplicated by name and value, through a
  /// multi-row INSERT prepared per useful-tag count.
  /// Hashtag (`t`) values are indexed lowercased: NIP-24
  /// asks clients for lowercase, but uppercase hashtags
  /// are accepted (profile.dart) and `#t` filters
  /// normalize the same way (filter.dart), so hashtag
  /// search is case-insensitive. The stored event keeps
  /// its signed tags untouched.
  void indexTags(String eventId, int createdAt, List<List<String>> tags) {
    final params = <Object?>[];
    _tagParams(params, eventId, createdAt, tags);
    _insertTagRows(params);
  }

  /// Indexes the tags of a whole write batch in a few
  /// multi-row INSERTs (chunks of 1,000 rows) instead of
  /// one statement per event: a 1,000-event frame of gift
  /// wraps carries ~1,000 tag rows, and per-event
  /// statements paid the FFI/statement overhead 1,000
  /// times. [deletedIds] are events a later replaceable
  /// in the same batch removed: their rows are skipped,
  /// exactly as if they had been inserted and deleted.
  void indexTagsBatch(
    List<({String id, int createdAt, List<List<String>> tags})> events,
    Set<String> deletedIds,
  ) {
    final params = <Object?>[];
    for (final e in events) {
      if (deletedIds.contains(e.id)) continue;
      _tagParams(params, e.id, e.createdAt, e.tags);
    }
    _insertTagRows(params);
  }

  /// Appends the deduplicated single-letter tag rows of
  /// one event to [params] (see [indexTags] history in
  /// git: deduplication and `t` lowercasing are unchanged).
  void _tagParams(
    List<Object?> params,
    String eventId,
    int createdAt,
    List<List<String>> tags,
  ) {
    final start = params.length;
    Set<(String, String)>? seen;
    for (final t in tags) {
      if (t.length < 2 || t[0].length != 1) continue;
      final name = t[0];
      final value = name == 't' ? t[1].toLowerCase() : t[1];
      final set = seen;
      if (set != null) {
        if (!set.add((name, value))) continue;
      } else {
        var duplicate = false;
        for (var i = start + 1; i < params.length; i += 4) {
          if (params[i] == name && params[i + 1] == value) {
            duplicate = true;
            break;
          }
        }
        if (duplicate) continue;
        if (params.length - start >= 24 * 4) {
          seen = <(String, String)>{
            for (var i = start + 1; i < params.length; i += 4)
              (params[i] as String, params[i + 1] as String),
            (name, value),
          };
        }
      }
      params.add(eventId);
      params.add(name);
      params.add(value);
      params.add(createdAt);
    }
  }

  /// Runs the multi-row tag INSERT for [params] in chunks
  /// of 1,000 rows (4,000 bound parameters, well under
  /// SQLite's limit), reusing the prepared statement per
  /// chunk size.
  void _insertTagRows(List<Object?> params) {
    const chunkRows = 1000;
    for (var offset = 0; offset < params.length; offset += chunkRows * 4) {
      final end = offset + chunkRows * 4 > params.length
          ? params.length
          : offset + chunkRows * 4;
      final count = (end - offset) ~/ 4;
      var stmt = _tagInsertsByCount[count];
      if (stmt == null) {
        stmt = _db.prepare(
          'INSERT OR IGNORE INTO event_tags '
          '(event_id, name, value, created_at) VALUES '
          '${List.filled(count, '(?, ?, ?, ?)').join(', ')}',
          persistent: true,
        );
        for (final (_, evicted) in _tagInsertsByCount.save(count, stmt)) {
          evicted.close();
        }
      }
      stmt.execute(params.sublist(offset, end));
    }
  }

  /// Deletes an event and its indexed tags by [id], through
  /// prepared statements.
  void deleteEvent(String id) {
    (_stmtDeleteTags ??= _db.prepare(
      'DELETE FROM event_tags WHERE event_id = ?',
      persistent: true,
    )).execute([id]);
    (_stmtDeleteEvent ??= _db.prepare(
      'DELETE FROM events WHERE id = ?',
      persistent: true,
    )).execute([id]);
  }

  /// Closes every prepared statement and both caches.
  void close() {
    _stmtInsert?.close();
    _stmtExists?.close();
    _stmtExistsWithSignature?.close();
    _stmtRowById?.close();
    _stmtDeletionById?.close();
    _stmtDeletionByCoordinate?.close();
    _stmtBegin?.close();
    _stmtCommit?.close();
    _stmtRollback?.close();
    _stmtSavepoint?.close();
    _stmtReleaseSavepoint?.close();
    _stmtRollbackSavepoint?.close();
    _stmtDeleteTags?.close();
    _stmtDeleteEvent?.close();
    _stmtDataVersion?.close();
    _stmtTotalChanges?.close();
    for (final stmt in _tagInsertsByCount.values) {
      stmt.close();
    }
    _tagInsertsByCount.clear();
    for (final stmt in _preparedSelects.values) {
      stmt.close();
    }
    _preparedSelects.clear();
    for (final list in _branchSelects.values) {
      for (final stmt in list) {
        stmt.close();
      }
    }
    _branchSelects.clear();
  }
}
