/// A pool of reader isolates for REQ read queries.
///
/// A cold latest_100/latest_500 reply is a few hundred
/// microseconds to a few milliseconds of SQLite and JSON
/// assembly (the printf in sqlite_queries.dart,
/// now that the pre-serialized `raw` column is opt-in).
/// On the main isolate that work serializes every
/// connection behind every other: with 8 connections
/// asking at once the relay answers at the single-query
/// rate no matter how many cores sit idle, and WebSocket,
/// EVENT and broadcast wait behind each query. Magnitude
/// answers these from memory on several reactors; this
/// pool is the SQLite version of the same shape: each
/// reader isolate opens its OWN read-only connection to
/// the same database file (WAL admits many readers and
/// the single writer stays on the main isolate; a
/// `Database` object cannot cross isolates), runs the
/// exact same query code with the exact same gates, and
/// returns the event bytes as one transferable list, so
/// the copy back is one handoff plus a view per event
/// instead of a message copy per event (packing them
/// into a single buffer by hand first measured worse:
/// latest_500 with 8 connections ~1,970 against ~1,320
/// us/query, an external bench).
///
/// Measured there (13,000 events, cold queries with the
/// hot cache budget at zero, alternating rounds, 3
/// readers on this shared VM): one connection pays the
/// round trip, latest_100 ~360 -> ~430 and latest_500
/// ~1,730 -> ~2,050 us/query; eight connections asking
/// at once gain the parallelism, latest_100 ~380 ->
/// ~320, latest_500 ~1,900 -> ~1,390 and tag ~465 ->
/// ~385 us/query. A hot-cache hit and a small reply
/// never pay any of this (below).
///
/// The trimmed tail of a reply moves too, once it is
/// fetched late in batches by id (bytesByIds), as do
/// the liveIds revalidation of an unsent tail after a
/// drain wait and an exact count the main isolate's
/// count cache missed: each is an IN-list probe per id
/// or a scan that otherwise serializes behind every
/// other connection on the main isolate.
///
/// What does NOT move: the hot result cache (checked on
/// the main isolate first, a hit never dispatches), the
/// count cache (checked first likewise), small replies
/// and small tail batches (the caller keeps total limits
/// under [readerDispatchMinLimit] and tail batches under
/// the same floor on the main isolate, where the work
/// costs less than the isolate round trip), the
/// expired-event purge (readers filter expiration in
/// SQL like everyone; the physical purge keeps running
/// on main-isolate queries and counts), and every write.
/// A reader reply is stored in the hot cache only if the
/// database generation did not change while it ran
/// (sqlite_queries.dart), so a write landing mid-query
/// can never be hidden by the cache.
///
/// Fallback is total: no database path (in-memory store),
/// an encrypted database (the passphrase is not copied
/// into reader isolates), a pool that cannot start, a
/// full queue, a dead reader or a query error all answer
/// null and the caller runs the query on the main
/// isolate exactly as before the pool. A worker count of
/// 0 disables the pool.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'filter.dart';
import 'limits.dart';
import 'relay_config.dart';
import 'search_window.dart';
import 'sqlite_gates.dart';
import 'sqlite_prepared.dart';
import 'sqlite_counts.dart';
import 'sqlite_queries.dart';
import 'sqlite_store.dart';

/// Smallest total REQ limit worth dispatching to a
/// reader: below it the query itself (latest_1, a miss)
/// costs about as much as the isolate round trip and the
/// bytes handoff, so the main isolate answers it
/// directly. Measured with an external bench (cold
/// queries, hot cache budget zero, alternating rounds).
const readerDispatchMinLimit = 32;

/// One cold REQ reply as computed by a reader isolate:
/// the same events, order, gates and `more` hint as
/// `SqliteStore.queryBytesWithMore`, plus the earliest
/// expiration for the hot cache.
typedef ReaderReply = ({
  List<({String id, Uint8List bytes})> events,
  bool? hasMore,
  int? minExpiration,
});

class _Job {
  _Job(this.id, this.kind, this.payload);
  final int id;

  /// Which read this job runs ('query', 'bytes', 'live'
  /// or 'count'): the reply shape differs per kind, so
  /// the unpacking on this side keys off it.
  final String kind;
  final List<Object?> payload;
  final completer = Completer<Object?>();
}

class _Worker {
  Isolate? isolate;
  SendPort? port;
  _Job? current;
  final responses = ReceivePort();
  final errors = ReceivePort();
  final exit = ReceivePort();
  bool get isFree => port != null && current == null;
}

/// Parallel read-query pool; see the library doc above
/// for what moves, what stays and the fallback rules.
class ReaderPool {
  /// Creates a pool over [store]. [workers] defaults to
  /// [defaultWorkers]; pass 0 to disable the pool.
  /// [queueCap] bounds how many queries may wait for a
  /// free reader before new work falls back to the main
  /// isolate.
  ReaderPool(this._store, {int? workers, this.queueCap = maxReaderQueue})
    : workers = _capped(workers ?? _store.config.sqlReaderWorkers);

  /// The configured count (default 0 = off, relay_config.dart)
  /// capped to the cores available for readers: every
  /// core minus the main isolate, at least 1 when enabled.
  /// The configured value does not change; only how many
  /// isolates actually start on this machine.
  static int _capped(int configured) {
    if (configured <= 0) return 0;
    final cap = Platform.numberOfProcessors - 1;
    final room = cap < 1 ? 1 : cap;
    return configured > room ? room : configured;
  }

  final SqliteStore _store;

  /// Reader isolates. 0 means disabled.
  int workers;

  /// Maximum queries waiting for a free reader.
  final int queueCap;

  /// Readers that would start with the stock config on
  /// this machine: none, sql_reader_workers defaults to
  /// 0 (disabled) because the WS isolates read SQL
  /// themselves. Each reader holds its own SQLite page
  /// cache (its share of the sqlite_mb budget) and a reply
  /// in flight can transiently materialize up to four
  /// times the output queue budget, as the single-query
  /// REQ path already bounds on the main isolate.
  static int defaultWorkers() => _capped(const RelayConfig().sqlReaderWorkers);

  final _queue = Queue<_Job>();
  final _workers = <_Worker>[];
  var _sequence = 0;
  var _inFlight = 0;
  var _started = false;
  var _broken = false;
  var _closed = false;
  var _replacements = 0;

  /// Accepted queries not yet completed (queued plus
  /// running).
  int get inFlight => _inFlight;

  /// Turns the pool off before it starts (relay.dart:
  /// with WS workers active each WS isolate reads SQL
  /// itself, so a separate reader pool would only spend
  /// memory; the operator can still force it on with an
  /// explicit sql_reader_workers in relay.toml). No-op
  /// once started.
  void disableBeforeStart() {
    if (!_started) workers = 0;
  }

  /// Live readers whose database is open and port ready
  /// (for tests/diagnostics).
  int get ready => _workers.where((t) => t.port != null).length;

  /// Whether the pool can take work at all: workers
  /// enabled, a plain database file to open read-only,
  /// not broken and not closed.
  bool get active =>
      workers > 0 &&
      !_broken &&
      !_closed &&
      _store.databasePath != null &&
      _store.databasePath != ':memory:' &&
      !_store.databaseEncrypted;

  /// Runs one cold REQ byte query on a reader isolate.
  /// Returns null when the pool cannot take it (see
  /// [active], full queue, dead reader, query error):
  /// the caller then runs it on the main isolate, so a
  /// REQ is never rejected or answered differently
  /// because of the pool.
  Future<ReaderReply?> queryBytes(
    List<Filter> filters, {
    Set<String> authenticated = const {},
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
    bool trackExpiration = true,
  }) async {
    final reply = await _submit('query', [
      [for (final f in filters) _filterMap(f)],
      authenticated.toList(),
      hideGroups.toList(),
      hideGroupMetadata.toList(),
      trackExpiration,
    ]);
    return reply as ReaderReply?;
  }

  /// The trimmed tail of a REQ reply, fetched late in
  /// batches by id (sqlite_queries.dart, bytesByIds):
  /// the same IN-list probe and JSON assembly as the
  /// main isolate, on a reader, so several slow clients
  /// draining at once do not serialize their tail
  /// batches -- each one an IN probe per id plus a
  /// payload assembly, ~905 us for 250 ids in process
  /// -- behind each other and behind EVENT handling.
  /// Null on any pool fallback, exactly as [queryBytes]:
  /// the caller fetches on the main isolate instead.
  /// An id deleted or expired meanwhile simply does not
  /// come back, as on the main isolate: the expiration
  /// filter is in the SQL either way.
  Future<Map<String, Uint8List>?> bytesByIds(List<String> ids) async {
    final reply = await _submit('bytes', [ids]);
    return reply as Map<String, Uint8List>?;
  }

  /// Which of [ids] still exist and have not expired
  /// (sqlite_queries.dart, liveIds): the revalidation
  /// of a prefetched reply's unsent tail after a drain
  /// wait. The probe is one primary-key lookup per id
  /// (~564 us for 250 ids in process), so under several
  /// draining clients it moves to a reader like
  /// [bytesByIds]. Null on any pool fallback.
  Future<Set<String>?> liveIds(List<String> ids) async {
    final reply = await _submit('live', [ids]);
    return reply as Set<String>?;
  }

  /// An exact NIP-45 count (sqlite_counts.dart) on a
  /// reader: the same gates and expiration filter, no
  /// purge (read-only connection; expired rows are
  /// filtered in SQL and the physical purge keeps
  /// running on the main isolate) and no count cache
  /// here -- the caller checks the main isolate's cache
  /// first and only dispatches a miss, so a repeat count
  /// never pays a recount. Null on any pool fallback.
  Future<int?> count(
    List<Filter> filters, {
    Set<String> authenticated = const {},
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
  }) async {
    final reply = await _submit('count', [
      [for (final f in filters) _filterMap(f)],
      authenticated.toList(),
      hideGroups.toList(),
      hideGroupMetadata.toList(),
    ]);
    return reply as int?;
  }

  // One job to the pool, or null when it cannot take
  // work (see [active], full queue, dead reader, query
  // error): every caller then runs the same read on the
  // main isolate, so no reply is ever rejected or
  // answered differently because of the pool.
  Future<Object?> _submit(String kind, List<Object?> payload) {
    if (!active || _inFlight >= workers + queueCap) {
      return Future.value(null);
    }
    _inFlight++;
    final job = _Job(++_sequence, kind, payload);
    _queue.add(job);
    _startLazily();
    _dispatch();
    return job.completer.future;
  }

  // The parsed filter back to a plain map for the trip
  // to the reader, which parses it again with the same
  // Filter constructor (deduplication and #t lowercasing
  // are idempotent). Unknown keys were already dropped
  // at parse time on the main isolate, as before.
  static Map<String, Object?> _filterMap(Filter f) => {
    if (f.ids != null) 'ids': f.ids,
    if (f.authors != null) 'authors': f.authors,
    if (f.kinds != null) 'kinds': f.kinds,
    if (f.since != null) 'since': f.since,
    if (f.until != null) 'until': f.until,
    if (f.limit != null) 'limit': f.limit,
    if (f.search != null) 'search': f.search,
    for (final e in f.tagFilters.entries) '#${e.key}': e.value,
  };

  /// Starts the readers and waits until their databases
  /// are open, so isolate startup and the first page
  /// reads are paid once up front. The relay calls this
  /// when it starts listening; on failure the pool stays
  /// broken and [queryBytes] falls back to the main
  /// isolate. This never throws.
  Future<void> start() async {
    if (!active || _started) return;
    _startLazily();
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (!_broken &&
        !_closed &&
        ready < workers &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  void _startLazily() {
    if (_started) return;
    _started = true;
    // The sqlite_mb page-cache budget is for the whole
    // relay: the main connection keeps its share and
    // each reader gets an equal share, instead of every
    // connection holding the full budget.
    final shareKiB = _store.config.sqliteCacheKiB ~/ (workers + 1);
    try {
      _store.db.execute('PRAGMA cache_size = -$shareKiB');
    } catch (_) {
      // Store already closed: no pool, main-isolate
      // fallback for everything.
      _broken = true;
      _drainWithFallback();
      return;
    }
    for (var i = 0; i < workers; i++) {
      _createWorker();
    }
  }

  void _createWorker() {
    final t = _Worker();
    _workers.add(t);
    t.responses.listen((message) {
      if (message is SendPort) {
        t.port = message;
        _dispatch();
        return;
      }
      if (message is String) {
        // The reader could not open the database (for
        // example a WAL file it may not read): the pool
        // is broken and everything falls back.
        _broken = true;
        _workerDied(t, replace: false);
        _drainWithFallback();
        return;
      }
      final m = message as List;
      final job = t.current;
      t.current = null;
      if (job != null && job.id == m[0]) {
        _complete(job, _unpack(job.kind, m));
      }
      _dispatch();
    });
    t.errors.listen((_) => _workerDied(t));
    t.exit.listen((_) => _workerDied(t));
    _spawn(t);
  }

  Future<void> _spawn(_Worker t) async {
    final config = _store.config;
    try {
      t.isolate = await Isolate.spawn(
        _reader,
        [
          t.responses.sendPort,
          _store.databasePath,
          config.maxLimit,
          config.privateEvents,
          // Prepared-statement cache budget split across
          // readers, at least 1 MB each.
          config.preparedCacheMb ~/ workers < 1
              ? 1
              : config.preparedCacheMb ~/ workers,
          config.sqliteCacheKiB ~/ (workers + 1),
        ],
        onError: t.errors.sendPort,
        onExit: t.exit.sendPort,
      );
      if (_closed) t.isolate?.kill(priority: Isolate.immediate);
    } catch (_) {
      // No isolates (a restricted platform): main-isolate
      // queries for everything, as before the pool.
      _broken = true;
      _workerDied(t, replace: false);
      _drainWithFallback();
    }
  }

  // Replies from the reader, per job kind; a short
  // reply ([jobId, null]) means the read failed there
  // and null here makes the caller re-run it on the
  // main isolate, where a real SQL error surfaces
  // exactly as it did before the pool.
  // 'query': [jobId, hasMoreCode, minExpiration, ids,
  // lengths, transferableBytes]; 'bytes': [jobId, ids,
  // lengths, transferableBytes]; 'live': [jobId, ids];
  // 'count': [jobId, count].
  Object? _unpack(String kind, List<dynamic> m) {
    switch (kind) {
      case 'query':
        if (m.length < 6) return null;
        final ids = (m[3] as List).cast<String>();
        final lengths = (m[4] as List).cast<int>();
        final packed = (m[5] as TransferableTypedData)
            .materialize()
            .asUint8List();
        final events = <({String id, Uint8List bytes})>[];
        var offset = 0;
        for (var i = 0; i < ids.length; i++) {
          events.add((
            id: ids[i],
            bytes: Uint8List.sublistView(packed, offset, offset + lengths[i]),
          ));
          offset += lengths[i];
        }
        return (
          events: events,
          hasMore: switch (m[1] as int) {
            1 => true,
            0 => false,
            _ => null,
          },
          minExpiration: m[2] as int?,
        );
      case 'bytes':
        if (m.length < 4) return null;
        final ids = (m[1] as List).cast<String>();
        final lengths = (m[2] as List).cast<int>();
        final packed = (m[3] as TransferableTypedData)
            .materialize()
            .asUint8List();
        final byId = <String, Uint8List>{};
        var offset = 0;
        for (var i = 0; i < ids.length; i++) {
          byId[ids[i]] = Uint8List.sublistView(
            packed,
            offset,
            offset + lengths[i],
          );
          offset += lengths[i];
        }
        return byId;
      case 'live':
        if (m.length < 2) return null;
        return (m[1] as List).cast<String>().toSet();
      case 'count':
        if (m.length < 2) return null;
        return m[1] as int;
    }
    return null;
  }

  /// A reader died (error or unexpected exit): its
  /// current query falls back to the main isolate and a
  /// replacement is started, capped so a persistent
  /// failure cannot loop forever.
  void _workerDied(_Worker t, {bool replace = true}) {
    if (!_workers.remove(t)) return;
    t.responses.close();
    t.errors.close();
    t.exit.close();
    final job = t.current;
    t.current = null;
    if (job != null) _complete(job, null);
    if (_closed || !replace) return;
    if (++_replacements > workers * 4) {
      _broken = true;
      _drainWithFallback();
      return;
    }
    _createWorker();
  }

  void _dispatch() {
    for (final t in _workers) {
      if (_queue.isEmpty) return;
      if (!t.isFree) continue;
      final job = _queue.removeFirst();
      t.current = job;
      t.port!.send([job.id, job.kind, ...job.payload]);
    }
  }

  void _complete(_Job job, Object? reply) {
    _inFlight--;
    if (!job.completer.isCompleted) {
      job.completer.complete(reply);
    }
  }

  /// Broken or closing pool: everything queued falls
  /// back to the main isolate.
  void _drainWithFallback() {
    while (_queue.isNotEmpty) {
      _complete(_queue.removeFirst(), null);
    }
  }

  /// Clean shutdown: stops accepting new queries
  /// ([queryBytes] answers null), waits for in-flight
  /// queries and kills the readers. If something hangs,
  /// after 5 seconds it kills them anyway and completes
  /// whatever is pending with the main-isolate fallback.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _drainWithFallback();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (_inFlight > 0 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (final t in _workers.toList()) {
      t.isolate?.kill(priority: Isolate.immediate);
      _workerDied(t, replace: false);
    }
    _drainWithFallback();
  }
}

/// Reader isolate entry point: opens its own read-only
/// connection to the database file (WAL: many readers,
/// the writer stays on the main isolate), builds the
/// same query stack the store uses with a no-op purge,
/// announces its port and answers each job with the
/// event bytes as one transferable list.
/// Arguments: [mainPort, path, maxLimit, privateEvents,
/// preparedCacheMb, pageCacheKiB]. If the database
/// cannot be opened it answers the error as a string
/// and exits; the pool then falls back for good.
void _reader(List<Object?> args) {
  final mainPort = args[0] as SendPort;
  final Database db;
  try {
    db = sqlite3.open(args[1] as String, mode: OpenMode.readOnly);
    // busy_timeout like the writer connection: a reader
    // starting while a checkpoint holds the WAL waits
    // instead of failing. cache_size is this reader's
    // share of the sqlite_mb budget (see _startLazily).
    db.execute('PRAGMA busy_timeout = 5000');
    db.execute('PRAGMA cache_size = -${args[5] as int}');
    // Touch the schema and the newest page now, so a
    // database this connection cannot actually read
    // (permissions, WAL recovery) fails at startup, not
    // on the first REQ.
    db.select(
      'SELECT id FROM events ORDER BY created_at DESC, id ASC '
      'LIMIT 1',
    );
  } catch (e) {
    mainPort.send('reader cannot open database: $e');
    return;
  }
  final config = RelayConfig(
    maxLimit: args[2] as int,
    privateEvents: args[3] as bool,
    preparedCacheMb: args[4] as int,
    // No hot cache in readers: the main isolate owns it
    // and checks it before dispatching. No count cache
    // either: the caller checks the main isolate's
    // before dispatching a count miss.
    queriesCacheMb: 0,
    countsCacheMb: 0,
  );
  final prepared = PreparedStatements(db, config);
  final queries = SqliteQueries(
    prepared,
    SqliteGates(prepared, privateEvents: config.privateEvents),
    SearchWindow(prepared),
    // Read-only connection: no purge here. Expired
    // events are filtered in SQL; the physical purge
    // runs on the main isolate.
    ([int? now, int? limit, int? knownTotalChanges]) => 0,
    config,
  );
  final counts = SqliteCounts(
    prepared,
    SqliteGates(prepared, privateEvents: config.privateEvents),
    // Read-only connection: no purge here, as above.
    ([int? now, int? limit]) => 0,
    config,
  );
  final port = ReceivePort();
  mainPort.send(port.sendPort);
  port.listen((message) {
    final m = message as List;
    try {
      switch (m[1] as String) {
        case 'query':
          final r = queries.queryBytesCold(
            [
              for (final f in m[2] as List)
                Filter((f as Map).cast<String, dynamic>()),
            ],
            authenticated: (m[3] as List).cast<String>().toSet(),
            hideGroups: (m[4] as List).cast<String>().toSet(),
            hideGroupMetadata: (m[5] as List).cast<String>().toSet(),
            trackExpiration: m[6] as bool,
          );
          mainPort.send([
            m[0],
            switch (r.hasMore) {
              true => 1,
              false => 0,
              null => -1,
            },
            r.minExpiration,
            [for (final e in r.events) e.id],
            [for (final e in r.events) e.bytes.length],
            TransferableTypedData.fromList([for (final e in r.events) e.bytes]),
          ]);
        case 'bytes':
          final byId = queries.bytesByIds((m[2] as List).cast<String>());
          mainPort.send([
            m[0],
            byId.keys.toList(),
            [for (final b in byId.values) b.length],
            TransferableTypedData.fromList(byId.values.toList()),
          ]);
        case 'live':
          mainPort.send([
            m[0],
            queries.liveIds((m[2] as List).cast<String>()).toList(),
          ]);
        case 'count':
          mainPort.send([
            m[0],
            counts.count(
              [
                for (final f in m[2] as List)
                  Filter((f as Map).cast<String, dynamic>()),
              ],
              authenticated: (m[3] as List).cast<String>().toSet(),
              hideGroups: (m[4] as List).cast<String>().toSet(),
              hideGroupMetadata: (m[5] as List).cast<String>().toSet(),
            ),
          ]);
        default:
          mainPort.send([m[0], null]);
      }
    } catch (_) {
      // The caller re-runs the read on the main isolate,
      // where a real error surfaces as before the pool.
      mainPort.send([m[0], null]);
    }
  });
}
