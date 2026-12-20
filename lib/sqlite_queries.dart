/// Filtered event queries, all in SQL: events, JSON texts
/// assembled by SQLite and ids in batches, with the NIP-67
/// `more` hint without counting everything.
library;

import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'cache_lru.dart';
import 'search.dart';
import 'relay_config.dart';
import 'sql_query.dart';
import 'event.dart';
import 'event_row.dart';
import 'filter.dart';
import 'limits.dart' show expiredPurgeBatch;
import 'sqlite_gates.dart';
import 'sqlite_prepared.dart';
import 'driver_tag.dart';
import 'search_window.dart';

/// The stored pre-serialized event JSON (`raw` column,
/// filled at insert: sqlite_prepared.dart), with the
/// printf expression as fallback for rows an older
/// binary wrote after the backfill, so a NULL `raw` never
/// changes what is served. CASE short-circuits: with `raw`
/// present the printf is not evaluated. Measured
/// over 100 events of ~886 B, raw against assembling:
/// ~120 against ~222 µs in the single ordered query and
/// ~253 against ~354 µs in the IN-by-ids fetch
/// (.tmp/diag_bytes2.dart).
const _eventJson = 'CASE WHEN events.raw IS NOT NULL '
    'THEN CAST(events.raw AS TEXT) ELSE $storedEventJsonSql END';
const _eventBytes = 'CASE WHEN events.raw IS NOT NULL '
    'THEN events.raw ELSE CAST($storedEventJsonSql AS BLOB) END';

/// The event id inside its assembled JSON bytes: the
/// printf (and the stored `raw`) always starts
/// `{"id":"<id>",...`, so the id is the text between the
/// quote at byte 6 and the next quote. The slim cold
/// shape reads it from there instead of selecting the id
/// column: materializing a 64-char TEXT column per row
/// through the FFI cost ~35 us at limit 100 and ~130 at
/// 500 of a ~214/~1,022 us raw select, against ~7/~12
/// for extracting it from bytes already in hand
/// (.tmp/bench_sql.dart, 13,000 events, varied until,
/// sink identical). A stored id of another length (a row
/// written directly, bypassing validation) falls back to
/// scanning for the closing quote, so the id returned is
/// still the one the JSON carries.
String _idFromEventBytes(Uint8List bytes) {
  if (bytes.length > 72 && bytes[71] == 0x22) {
    return String.fromCharCodes(bytes, 7, 71);
  }
  var end = 7;
  while (end < bytes.length && bytes[end] != 0x22) {
    end++;
  }
  return String.fromCharCodes(bytes, 7, end);
}

/// Same id extraction for the assembled JSON text, which
/// starts `{"id":"<id>",...` exactly like the bytes.
String _idFromEventText(String text) {
  if (text.length > 72 && text.codeUnitAt(71) == 0x22) {
    return text.substring(7, 71);
  }
  final end = text.indexOf('"', 7);
  return text.substring(7, end < 0 ? text.length : end);
}

/// Whether [id] is exactly 64 hex characters: the picked
/// exact-ids path (below) embeds the ids in a JSON array
/// literal for `json_each`, which is only safe -- no
/// quote, backslash or control character can break out
/// of its string -- when every id is hex. A non-hex id
/// simply keeps the flat `IN` path, same rows either way.
bool _isHex64(String id) {
  if (id.length != 64) return false;
  for (final c in id.codeUnits) {
    if (!((c >= 0x30 && c <= 0x39) ||
        (c >= 0x61 && c <= 0x66) ||
        (c >= 0x41 && c <= 0x46))) {
      return false;
    }
  }
  return true;
}

/// Runs filtered event queries against the SQLite store.
///
/// Each filter becomes one indexed SELECT with its own limit;
/// results are deduplicated across filters and ordered by
/// created_at descending, then id ascending. Private events
/// (NIP-04/17) and hidden groups are gated in SQL, expired
/// events (NIP-40) are purged before serving, and the NIP-67
/// `more` hint is derived from one extra row per filter
/// instead of counting every match.
class SqliteQueries {
  /// Creates the query helper over the prepared statements,
  /// the privacy/group gates, the search window and the
  /// expired-event purge callback. [config] defaults to the
  /// relay configuration currently in effect.
  SqliteQueries(this._prepared, this._gates, this._window, this._purgeExpired,
      [RelayConfig? config])
      : config = config ?? RelayConfig.current;

  /// Relay configuration; its max limit caps every filter,
  /// even when the client asks for no limit.
  final RelayConfig config;

  final PreparedStatements _prepared;

  // SQL text of the by-ids batch fetches (liveIds,
  // textsByIds, bytesByIds) by batch length: the shape
  // depends only on how many rows the VALUES list
  // carries, and rebuilding the row join plus the
  // interpolated statement cost ~17 us at 250 ids and
  // ~34 at 500 of an ~860/~2,180 us fetch, before the
  // prepared-statement cache even hashed the result
  // (.tmp/bench_tail2.dart, 2,000 events). Keyed by
  // (shape, length), cleared whole when full; batch
  // lengths above the handler's 1,000 cap are not cached.
  //
  // The batch enters as a VALUES co-routine joined
  // against the events primary key, not as an IN list:
  // SQLite materializes an IN list into an ephemeral
  // B-tree and inserts every id into it before probing,
  // which at 500 ids cost more than the probes
  // themselves, while the VALUES rows probe the primary
  // key directly in batch order. CROSS JOIN pins that
  // order, so the planner can never flip to scanning
  // events and probing the batch. A duplicated id in
  // the batch probes twice and the map/set the caller
  // builds deduplicates it, exactly as the IN list's
  // ephemeral index did; expired and missing ids stay
  // absent either way. Measured in process, 2,000
  // kind-1 events, before/after AOT binaries alternated
  // x3 (.tmp/bench_tail_values.dart, sink identical):
  // bytesByIds 32 ids ~97-100 to ~89-92 us, 100 ~298-316
  // to ~271-290, 250 ~797-806 to ~714-725, 500
  // ~2,039-2,065 to ~1,409-1,457, 1,000 ~3,555-3,613
  // to ~2,886-2,947; liveIds 250 ~489-502 to ~416-431,
  // 500 ~1,388-1,420 to ~832-844. Sorting the batch
  // first was measured in the same bench and rejected:
  // the sort (~61 us at 250 ids) costs more than the
  // probe locality it buys, and group_concat of the
  // payloads lost outright (~1,278 us at 250 ids).
  final _byIdsSql = <(int, int), String>{};

  String _byIdsStatement(int shape, int count, String Function(String) build) {
    if (count > 1000) return build(List.filled(count, '(?)').join(', '));
    final key = (shape, count);
    final cached = _byIdsSql[key];
    if (cached != null) return cached;
    if (_byIdsSql.length >= 64) _byIdsSql.clear();
    return _byIdsSql[key] = build(List.filled(count, '(?)').join(', '));
  }

  final SqliteGates _gates;
  final SearchWindow _window;
  final int Function([int?, int?, int?]) _purgeExpired;

  // Hot REQ result cache for queryBytesWithMore: the same
  // filters with the same gates repeat constantly (every
  // client opening the same feed), and re-running the query
  // was most of a latest_100/latest_500 reply (~240/~1,160
  // us in process against Magnitude's in-memory answers,
  // an external bench). An entry is valid only while
  // the database generation (total_changes, data_version,
  // as in the count cache) is unchanged -- any insert,
  // deletion, replacement, vanish, moderation or purge on
  // any path invalidates it, so a cached reply can never
  // outlive a write -- and while none of the served events
  // (nor the extra row behind the `more` hint) has expired
  // (NIP-40): the entry keeps their earliest expiration and
  // is dropped once the clock passes it. The key carries
  // the filters plus the authenticated pubkeys and hidden
  // groups, so a private or group-gated reply is only ever
  // served to the same gate set that produced it. Bounded
  // by queries_mb with LRU eviction by bytes; a single
  // reply over an eighth of the budget is not stored, so
  // one huge result cannot evict everything else. A hit
  // returns the stored list as is: copying it per hit
  // cost ~1.4 us at limit 500 of a ~15.8 us hit and ~0.5
  // at limit 100 (.tmp/bench_hitpath.dart, 13,000 events,
  // before/after binaries alternated), and no caller
  // mutates the reply (the REQ handler builds its own
  // ids/prefetched lists from it), so the contract on
  // [queryBytesWithMore] is: never mutate a reply.
  // Guarding the list instead was measured and rejected:
  // List.unmodifiable copies with a per-element check
  // (~3.7 us at 500 against ~1.7 for the copy it
  // replaced, .tmp/bench_list.dart), UnmodifiableListView
  // iterates at twice the cost, and a fixed-length stored
  // list made the whole hit path slower again (~15.5
  // against ~14.3 us at 500, same bench). The cold reply
  // keeps its own list, copied once into the cache at
  // store time, so mutating a cold reply cannot reach
  // the entry. The event bytes are shared and never
  // mutated (assembleEventMessage copies them).
  late final _hotCache = CacheLruBytes<
      String,
      ({
        int changes,
        int version,
        int? minExpiration,
        bool? hasMore,
        List<({String id, Uint8List bytes})> events,
        int bytesTotal,
      })>(
    byteBudget: config.queryCacheBytes,
    estimateBytes: (key, v) =>
        key.length + v.bytesTotal + v.events.length * 80 + 64,
  );

  // Admission ghost for the hot cache: keys seen once,
  // without their replies. Retaining every cold reply
  // until eviction made varied queries (each until/author
  // different, never repeated) pay for keeping hundreds
  // of event byte lists alive and then collecting them:
  // with queries_mb = 32 against 0, always-miss cold
  // queries measured ~1,935-2,164 against ~1,618-1,699
  // us at limit 500 and ~425-490 against ~334-414 at
  // limit 100 in process (13,000 events, .tmp/
  // bench_hotstore.dart). So a reply is stored only from
  // the second sight of its key: the first sight leaves
  // just the key here, bounded to a sixteenth of the
  // queries budget, and a repeated feed pays one extra
  // cold query before its hits start. The ghost carries
  // no reply and no gate data beyond the key itself, and
  // admission never changes what is served: a stored
  // reply is still validated by generation and
  // expiration exactly as before.
  late final _hotGhost = CacheLruBytes<String, bool>(
    byteBudget: config.queryCacheBytes ~/ 16,
    estimateBytes: (key, v) => key.length + 64,
  );

  (int, int) _generation() => _prepared.generation();

  // Hot-cache key built by hand with length prefixes
  // instead of jsonEncode over nested lists: the encoding
  // is uniquely parseable (every list carries its count,
  // every string its length, integers are comma/semicolon
  // terminated, null is '-'), so distinct filter/gate sets
  // never share a key, and the same set always builds the
  // same key (tag letters and the authenticated set
  // sorted, as before; a set of at most one needs no sort;
  // the hidden-groups sets enter as gateSetToken tokens,
  // see below). Every hit paid
  // the jsonEncode, ~1.6-2.8 us of the ~13.5 us repeated
  // latest_1/miss hit, against ~0.6-0.8 us by hand
  // (external bench, AOT).
  //
  // The common single-filter shapes (one kind, one author
  // with one kind, one kind with one tag value, no
  // ids/since/until/search) build the filter part as one
  // interpolated string instead of dozens of StringBuffer
  // writes through closures: ~0.85 to ~0.14 us for the
  // kinds-only key and ~1.08 to ~0.3 for author+kind
  // (.tmp/bench_key.dart, AOT, keys byte-identical). The
  // gate suffix is appended exactly as the general path
  // encodes it, so a fast-path key equals the key the
  // general path would build for the same query. The
  // general path collects pieces and joins them once,
  // which also beat the StringBuffer writes on the
  // measured shapes.
  static String _hotKey(List<Filter> filters, Set<String> authenticated,
      Set<String> hideGroups, Set<String> hideGroupMetadata) {
    if (filters.length == 1) {
      final f = filters[0];
      if (f.ids == null &&
          f.since == null &&
          f.until == null &&
          f.search == null) {
        final kinds = f.kinds;
        final limit = f.limit ?? '-';
        String? head;
        if (f.authors == null && f.tagFilters.isEmpty) {
          if (kinds == null) {
            head = '1:---;-;-;$limit;-0:';
          } else if (kinds.length == 1) {
            head = '1:--1:${kinds[0]},-;-;$limit;-0:';
          } else if (kinds.isEmpty) {
            head = '1:--0:-;-;$limit;-0:';
          }
        } else if (kinds != null && kinds.length == 1) {
          final authors = f.authors;
          if (authors != null && authors.length == 1 && f.tagFilters.isEmpty) {
            final a = authors[0];
            head = '1:-1:${a.length}:$a'
                '1:${kinds[0]},-;-;$limit;-0:';
          } else if (authors == null && f.tagFilters.length == 1) {
            final letter = f.tagFilters.keys.first;
            final values = f.tagFilters[letter]!;
            if (values.length == 1) {
              final v = values[0];
              head = '1:--1:${kinds[0]},-;-;$limit;-'
                  '1:$letter'
                  '1:${v.length}:$v';
            }
          }
        }
        if (head != null) {
          if (authenticated.isEmpty &&
              hideGroups.isEmpty &&
              hideGroupMetadata.isEmpty) {
            return '${head}0:0:0:';
          }
          return head +
              _hotGateSuffix(authenticated, hideGroups, hideGroupMetadata);
        }
      }
    }
    final parts = <String>['${filters.length}:'];
    void strings(List<String>? xs) {
      if (xs == null) {
        parts.add('-');
        return;
      }
      parts.add('${xs.length}:');
      for (final x in xs) {
        parts.add('${x.length}:');
        parts.add(x);
      }
    }

    for (final f in filters) {
      strings(f.ids);
      strings(f.authors);
      final kinds = f.kinds;
      if (kinds == null) {
        parts.add('-');
      } else {
        parts.add('${kinds.length}:');
        for (final k in kinds) {
          parts.add('$k,');
        }
      }
      parts.add('${f.since ?? '-'};${f.until ?? '-'};${f.limit ?? '-'};');
      final search = f.search;
      parts.add(search == null ? '-' : '${search.length}:$search');
      final tags = f.tagFilters;
      if (tags.isEmpty) {
        parts.add('0:');
      } else {
        final letters = tags.keys.toList();
        if (letters.length > 1) letters.sort();
        parts.add('${letters.length}:');
        for (final letter in letters) {
          parts.add(letter);
          strings(tags[letter]);
        }
      }
    }
    parts.add(_hotGateSuffix(authenticated, hideGroups, hideGroupMetadata));
    return parts.join();
  }

  // The gate part of the hot key: the authenticated set
  // encoded in full (it is mutated in place on AUTH), then
  // the hidden-groups sets. Those can hold every private
  // group on the relay and are shared immutable (see
  // gateSetToken), so they enter as a short memoized token
  // instead of a fresh sort and copy of every id per
  // lookup; a set of at most one id encodes inline, which
  // the '#' token form can never collide with.
  static String _hotGateSuffix(Set<String> authenticated,
      Set<String> hideGroups, Set<String> hideGroupMetadata) {
    final parts = <String>[];
    void strings(List<String> xs) {
      parts.add('${xs.length}:');
      for (final x in xs) {
        parts.add('${x.length}:');
        parts.add(x);
      }
    }

    void gate(Set<String> xs) {
      if (xs.length <= 1) {
        strings(xs.isEmpty ? const [] : [xs.first]);
      } else {
        strings(xs.toList()..sort());
      }
    }

    gate(authenticated);
    for (final xs in [hideGroups, hideGroupMetadata]) {
      if (xs.length <= 1) {
        gate(xs);
      } else {
        parts.add('#${gateSetToken(xs)};');
      }
    }
    return parts.join();
  }

  /// Queries with [filters], all in SQL: one indexed SELECT
  /// per filter with its own limit (NIP-01), deduplication
  /// across filters and a final order of created_at
  /// descending, id ascending. NIP-09 tombstones already
  /// deleted the event and block storing it again; NIP-40
  /// expiration is purged before serving. [authenticated]
  /// holds the authenticated pubkeys allowed to see private
  /// events; [hideGroups] and [hideGroupMetadata]
  /// hide the named groups and their metadata.
  List<Event> query(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) =>
      queryWithMore(filters,
              authenticated: authenticated,
              hideGroups: hideGroups,
              hideGroupMetadata: hideGroupMetadata)
          .events;

  /// Like [query], but also reports whether anything was
  /// left unsent (the NIP-67 `more` hint) without counting
  /// every match: each filter asks for `limit + 1` rows and
  /// the extra row proves there is more. `hasMore` is null
  /// only when it cannot be known without counting: the extra
  /// row already came through another filter (overlap), or
  /// some filter carries `limit: 0` (nothing is asked for,
  /// but matches may exist); then the handler falls back to
  /// an exact count.
  ({List<Event> events, bool? hasMore}) queryWithMore(List<Filter> filters,
      {Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      Set<String> hideGroupMetadata = const {}}) {
    final r = _queryWithMore(filters,
        columns: 'events.id, events.pubkey, events.created_at, '
            'events.kind, events.tags, events.content, events.sig',
        fromRow: eventFromRow,
        idOf: (e) => e.id,
        dateOf: (e) => e.createdAt,
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata);
    return (events: r.events, hasMore: r.hasMore);
  }

  /// Like [queryWithMore] but returns each event's JSON
  /// pre-serialized in the `raw` column (see [_eventJson]).
  /// The REQ handler sends it as is, skipping the
  /// decode/rebuild/encode round trip per row.
  ({List<String> texts, bool? hasMore}) queryTextsWithMore(List<Filter> filters,
      {Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      Set<String> hideGroupMetadata = const {}}) {
    final r = _queryWithMore<(String, int, String)>(filters,
        columns: 'events.id, events.created_at, $_eventJson AS text',
        fromRow: (f) => (
              f.columnAt(0) as String,
              f.columnAt(1) as int,
              f.columnAt(2) as String
            ),
        idOf: (e) => e.$1,
        dateOf: (e) => e.$2,
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata);
    return (texts: [for (final e in r.events) e.$3], hasMore: r.hasMore);
  }

  /// Like [queryTextsWithMore] but each event's JSON as
  /// UTF-8 bytes (`CAST(... AS BLOB)`), paired with its id,
  /// in one single query: ids and bytes together instead of
  /// [queryIdsWithMore] plus [bytesByIds] batches. The REQ
  /// handler takes this path only when the total limit
  /// bounds the transient materialization (limit x max
  /// message within four times the output queue budget),
  /// trimming what it retains to the free queue budget
  /// and fetching any trimmed tail in batches by id;
  /// larger results keep the batched ids-then-bytes path
  /// so a slow client never pins the whole result in
  /// memory. The id rides along
  /// so the handler can revalidate what is left unsent
  /// after waiting for the queue to drain (an event deleted
  /// or expired meanwhile is dropped, as in the batched
  /// path). Same gates, order and `more` hint as
  /// [queryWithMore]. Never mutate the returned events
  /// list: a reply served from the hot cache is the
  /// cache's own list (see _hotCache), shared with every
  /// later hit.
  ({List<({String id, Uint8List bytes})> events, bool? hasMore})
      queryBytesWithMore(List<Filter> filters,
          {Set<String> authenticated = const {},
          Set<String> hideGroups = const {},
          Set<String> hideGroupMetadata = const {}}) {
    final lookup = queryBytesCacheLookup(filters,
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata);
    final hit = lookup.hit;
    if (hit != null) return hit;
    final r = queryBytesCold(filters,
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata,
        knownGeneration: lookup.generation,
        trackExpiration: lookup.admit);
    queryBytesCacheStore(
        lookup.key, lookup.generation, r.events, r.hasMore, r.minExpiration,
        admit: lookup.admit);
    return (events: r.events, hasMore: r.hasMore);
  }

  /// Hot-cache lookup for [queryBytesWithMore], split out
  /// so the REQ path can check the cache on the main
  /// isolate before dispatching a cold query to a reader
  /// isolate (reader_pool.dart): a hit never leaves the
  /// main isolate. On a miss it returns the cache [key]
  /// and the database [generation] at lookup time, to hand
  /// back to [queryBytesCacheStore] with the computed
  /// reply, plus whether that reply may be stored at all
  /// (`admit`, the second-sight rule at [_hotGhost]: a
  /// key with a stale entry already proved it repeats,
  /// and so did a key still in the ghost).
  ({
    String key,
    (int, int) generation,
    bool admit,
    ({List<({String id, Uint8List bytes})> events, bool? hasMore})? hit
  }) queryBytesCacheLookup(List<Filter> filters,
      {Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      Set<String> hideGroupMetadata = const {}}) {
    // Materialize the hidden-groups table before reading
    // the generation: applying a changed set writes to it,
    // and that write must not invalidate the entry this
    // very query is about to look up (same reason as in
    // the count cache).
    _gates.groupsGate(hideGroups, hideGroupMetadata);
    final key = _hotKey(filters, authenticated, hideGroups, hideGroupMetadata);
    final generation = _generation();
    final cached = _hotCache[key];
    if (cached != null &&
        cached.changes == generation.$1 &&
        cached.version == generation.$2 &&
        (cached.minExpiration == null ||
            DateTime.now().millisecondsSinceEpoch ~/ 1000 <=
                cached.minExpiration!)) {
      // No purge on a hit: the generation proves nothing
      // was written since the reply was computed and the
      // expiration bound proves none of it has expired, so
      // the reply is byte-identical to a fresh query;
      // expired-row cleanup still runs on every uncached
      // query and count.
      return (
        key: key,
        generation: generation,
        admit: false,
        // The stored list is shared (see _hotCache), so
        // the hit hands it out without copying.
        hit: (events: cached.events, hasMore: cached.hasMore)
      );
    }
    var admit = cached != null;
    if (!admit && _hotGhost.byteBudget > 0) {
      if (_hotGhost[key] != null) {
        admit = true;
      } else {
        _hotGhost.save(key, true);
      }
    }
    return (key: key, generation: generation, admit: admit, hit: null);
  }

  /// The cold half of [queryBytesWithMore]: runs the SQL
  /// and returns the reply plus the earliest expiration
  /// among the served and extra rows, without touching
  /// the hot cache. This is what a reader isolate runs on
  /// its own read-only connection (reader_pool.dart),
  /// where its purge callback is a no-op: expired events
  /// are filtered in SQL either way, and the physical
  /// purge keeps running on the main isolate's queries
  /// and counts. [trackExpiration] is false when the
  /// caller will not store the reply (first sight of the
  /// key, see _hotGhost): the earliest expiration only
  /// bounds a cached entry's life, so the column is not
  /// even selected then, and minExpiration comes back
  /// null. A single filter without search also skips
  /// created_at and the id column on every SQL path: the
  /// final sort never runs, nothing else reads the date
  /// (the branch merge carries its own merge date), and
  /// each id is read out of the assembled bytes (see
  /// [_idFromEventBytes]). That covers the plain
  /// latest_100/500 shape, the single-value tag walk
  /// (`#t: [x]`, the common tag feed), whose flat JOIN
  /// orders by event_tags columns it does not select,
  /// the kind/tag branch merge and the picked wrapper's
  /// outer select. Only search keeps the full column
  /// list, so both shapes travel into [_queryWithMore]
  /// and it picks once the path is known. Every cold
  /// reply paid materializing both columns per row for
  /// values only the cache admission and the
  /// multi-filter sort use; the id alone was ~35 us at
  /// limit 100.
  ({
    List<({String id, Uint8List bytes})> events,
    bool? hasMore,
    int? minExpiration
  }) queryBytesCold(List<Filter> filters,
      {Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      Set<String> hideGroupMetadata = const {},
      (int, int)? knownGeneration,
      bool trackExpiration = true}) {
    final single =
        filters.length == 1 && searchTerms(filters.single.search).isEmpty;
    // One filter: the final sort in _queryWithMore never
    // runs (without search the SQL order stands, with
    // search relevance does), so the date is never read
    // and each row becomes the reply record directly.
    // The general path below carries (id, date, bytes)
    // tuples and remaps them into records afterwards:
    // that second list of 100/500 fresh records measured
    // ~1.4/~10 us on its own (.tmp/bench_remap.dart),
    // on top of the tuple each row already allocated.
    if (filters.length == 1) {
      final r = _queryWithMore<({String id, Uint8List bytes})>(filters,
          columns: 'events.id, events.created_at, $_eventBytes AS text'
              '${trackExpiration ? ', events.expiration' : ''}',
          fromRow: (f) =>
              (id: f.columnAt(0) as String, bytes: f.columnAt(2) as Uint8List),
          idOf: (e) => e.id,
          dateOf: (_) => 0,
          expirationOf: !trackExpiration ? null : (f) => f.columnAt(3) as int?,
          flatShape: !single
              ? null
              : (
                  columns: '$_eventBytes AS text'
                      '${trackExpiration ? ', events.expiration' : ''}',
                  fromRow: (f) {
                    final bytes = f.columnAt(0) as Uint8List;
                    return (id: _idFromEventBytes(bytes), bytes: bytes);
                  },
                  extraIdOf: (f) =>
                      _idFromEventBytes(f.columnAt(0) as Uint8List),
                  expirationOf:
                      !trackExpiration ? null : (f) => f.columnAt(1) as int?,
                ),
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata,
          knownGeneration: knownGeneration);
      return (
        events: r.events,
        hasMore: r.hasMore,
        minExpiration: r.minExpiration
      );
    }
    final r = _queryWithMore<(String, int, Uint8List)>(filters,
        columns: 'events.id, events.created_at, $_eventBytes AS text'
            '${trackExpiration ? ', events.expiration' : ''}',
        fromRow: (f) => (
              f.columnAt(0) as String,
              f.columnAt(1) as int,
              f.columnAt(2) as Uint8List
            ),
        idOf: (e) => e.$1,
        dateOf: (e) => e.$2,
        expirationOf: !trackExpiration ? null : (f) => f.columnAt(3) as int?,
        // The slim shape for a flat single-filter path
        // (see above): bytes only, id out of the bytes,
        // no date (this shape never reaches the final
        // sort). _queryWithMore falls back to the full
        // columns above on a wrapper path.
        flatShape: !single
            ? null
            : (
                columns: '$_eventBytes AS text'
                    '${trackExpiration ? ', events.expiration' : ''}',
                fromRow: (f) {
                  final bytes = f.columnAt(0) as Uint8List;
                  return (_idFromEventBytes(bytes), 0, bytes);
                },
                // The extra row behind hasMore: its id
                // comes out of its bytes too.
                extraIdOf: (f) => _idFromEventBytes(f.columnAt(0) as Uint8List),
                expirationOf:
                    !trackExpiration ? null : (f) => f.columnAt(1) as int?,
              ),
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata,
        knownGeneration: knownGeneration);
    final events = [for (final e in r.events) (id: e.$1, bytes: e.$3)];
    return (events: events, hasMore: r.hasMore, minExpiration: r.minExpiration);
  }

  /// Stores a cold reply in the hot cache under [key],
  /// tagged with the database [generation] captured at
  /// lookup time. No re-read of the generation on the
  /// synchronous path: both counters only move forward
  /// (total_changes on this connection, data_version on
  /// any other), so an entry stored after a write landed
  /// mid-query carries the older generation and can
  /// never match a later lookup -- it is simply dead
  /// until overwritten, exactly as skipping the store
  /// behaved, minus one generation read (~6.4 us under
  /// load, .tmp/bench_gen.dart) per cold query. The
  /// reader-isolate path passes [recheckGeneration]: its
  /// reply waited, writes are likelier, and a dead entry
  /// there would only evict live ones. Replies over an
  /// eighth of the budget are not stored, as before.
  void queryBytesCacheStore(
      String key,
      (int, int) generation,
      List<({String id, Uint8List bytes})> events,
      bool? hasMore,
      int? minExpiration,
      {bool recheckGeneration = false,
      bool admit = true}) {
    // First sight of the key (see _hotGhost): retaining
    // the reply costs more than recomputing it if the
    // query never repeats, so it is not stored.
    if (!admit) return;
    var bytesTotal = 0;
    for (final e in events) {
      bytesTotal += e.bytes.length;
    }
    if (bytesTotal > config.queryCacheBytes ~/ 8) return;
    if (recheckGeneration && _generation() != generation) return;
    _hotCache.save(key, (
      changes: generation.$1,
      version: generation.$2,
      minExpiration: minExpiration,
      hasMore: hasMore,
      events: List.of(events),
      bytesTotal: bytesTotal,
    ));
  }

  /// Which of [ids] still exist and have not expired
  /// (NIP-40): the REQ handler revalidates the unsent tail
  /// of a single-query reply after a drain wait, matching
  /// what the batched path gets for free by fetching each
  /// batch late.
  Set<String> liveIds(List<String> ids) {
    if (ids.isEmpty) return const {};
    final rows = _prepared.selectPrepared(
        _byIdsStatement(
            0,
            ids.length,
            (values) => 'WITH want(id) AS (VALUES $values) '
                'SELECT events.id AS id FROM want '
                'CROSS JOIN events ON events.id = want.id '
                'WHERE (events.expiration IS NULL '
                'OR events.expiration >= ?)'),
        [...ids, DateTime.now().millisecondsSinceEpoch ~/ 1000]);
    return {for (final f in rows) f.columnAt(0) as String};
  }

  /// Like [queryTextsWithMore] but only the ids, in the
  /// same order and with the same hint: the REQ handler
  /// fetches the texts in batches with [textsByIds]
  /// between drains of the output queue, instead of
  /// materializing the whole result before sending, so a
  /// large result does not sit in memory while the client
  /// is not reading.
  ({List<String> ids, bool? hasMore}) queryIdsWithMore(List<Filter> filters,
      {Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      Set<String> hideGroupMetadata = const {}}) {
    final r = _queryWithMore<(String, int)>(filters,
        columns: 'events.id, events.created_at',
        fromRow: (f) => (f.columnAt(0) as String, f.columnAt(1) as int),
        idOf: (e) => e.$1,
        dateOf: (e) => e.$2,
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata);
    return (ids: [for (final e in r.events) e.$1], hasMore: r.hasMore);
  }

  /// JSON text of each event in [ids] (the same assembled
  /// JSON as [queryTextsWithMore]), keyed by id: the handler
  /// asks for one batch at a time and sends in the order of
  /// [queryIdsWithMore]. An id deleted — or expired
  /// (NIP-40) — between the query and the batch simply does
  /// not come back.
  Map<String, String> textsByIds(List<String> ids) =>
      _jsonByIds(ids, blob: false);

  /// Like [textsByIds] but each event's JSON as the stored
  /// UTF-8 bytes of the `raw` column: this is
  /// the REQ handler path, which sends bytes. With text, every
  /// event paid three passes on the main thread — materialize
  /// the String out of SQLite, concatenate it with the
  /// `["EVENT",subId,` prefix and UTF-8 encode it in the
  /// output queue — to reach the same bytes SQLite already
  /// held in UTF-8.
  Map<String, Uint8List> bytesByIds(List<String> ids) =>
      _jsonByIds(ids, blob: true);

  // Only the payload column is selected: the map key is
  // read back out of the assembled JSON (see
  // _idFromEventBytes), the same slim shape the cold
  // query uses. Selecting events.id beside the payload
  // materialized a 64-char TEXT per row through the FFI
  // for a value the payload already carries: raw select
  // at 250 ids ~983 us with the id column against ~903
  // payload-only (.tmp/bench_tail2.dart, 2,000 events).
  Map<String, T> _jsonByIds<T>(List<String> ids, {required bool blob}) {
    if (ids.isEmpty) return const {};
    final rows = _prepared.selectPrepared(
        _byIdsStatement(
            blob ? 1 : 2,
            ids.length,
            (values) => 'WITH want(id) AS (VALUES $values) '
                'SELECT ${blob ? _eventBytes : _eventJson} AS text '
                'FROM want CROSS JOIN events ON events.id = want.id '
                'WHERE (events.expiration IS NULL '
                'OR events.expiration >= ?)'),
        [...ids, DateTime.now().millisecondsSinceEpoch ~/ 1000]);
    if (blob) {
      final result = <String, T>{};
      for (final f in rows) {
        final bytes = f.columnAt(0) as Uint8List;
        result[_idFromEventBytes(bytes)] = bytes as T;
      }
      return result;
    }
    final result = <String, T>{};
    for (final f in rows) {
      final text = f.columnAt(0) as String;
      result[_idFromEventText(text)] = text as T;
    }
    return result;
  }

  // minExpiration is the earliest NIP-40 expiration among
  // the served rows and each filter's extra row (the one
  // behind hasMore), or null when none expires; only the
  // hot cache reads it, through expirationOf.
  ({List<T> events, bool? hasMore, int? minExpiration}) _queryWithMore<T>(
      List<Filter> filters,
      {required String columns,
      required T Function(Row) fromRow,
      required String Function(T) idOf,
      required int Function(T) dateOf,
      String Function(Row)? extraIdOf,
      int? Function(Row)? expirationOf,
      // Alternative column shape used on every
      // non-search path (flat, branch merge, picked
      // wrapper outer select), where the shape may select
      // less than the full [columns] (queryBytesCold
      // passes bytes only, reading each id out of them
      // through extraIdOf, which the merge also uses as
      // its tie-break key). Search keeps [columns]. The
      // caller guarantees the shape answers the same rows
      // on those paths.
      ({
        String columns,
        T Function(Row) fromRow,
        String Function(Row) extraIdOf,
        int? Function(Row)? expirationOf
      })? flatShape,
      Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      Set<String> hideGroupMetadata = const {},
      (int, int)? knownGeneration}) {
    // NIP-40: one purge batch per query; whatever expired
    // remains is still not served, the WHERE filters
    // expiration (sql_query.dart, limits.dart
    // expiredPurgeBatch). [knownGeneration] is the
    // lookup's database generation, read with no write
    // since: its total_changes serves the purge
    // (sqlite_deletions.dart) and the whole pair keys
    // the rarity counts below (driver_tag.dart).
    _purgeExpired(null, expiredPurgeBatch, knownGeneration?.$1);
    // One filter without search: every SQL path below
    // returns each event once (kind branches are
    // disjoint, tag branches dedup in the merge or the
    // wrapper's GROUP BY, the driving tag letter and the
    // single-value probes hit the event_tags primary
    // key, multi-value letters are EXISTS, the FTS join
    // is one row per event) already ordered by
    // created_at descending, id ascending, so the dedup
    // set and the final sort only re-proved what SQL
    // guaranteed — together with the by-name row reads
    // they were most of the Dart overhead over the raw
    // query (latest_100 ~343 µs in the marcas bench
    // against ~154 µs for the raw select read by column
    // index, .tmp/diag11.dart). Rows are read by column
    // index everywhere below: every full column list
    // here starts with events.id, then created_at, then
    // the payload, and the picked wrapper and the search
    // window preserve that order; the branch merge
    // appends its merge date after the payload columns.
    // The slim byte shape (flatShape, queryBytesCold)
    // selects only the payload. With search the
    // relevance order and the window keep the general
    // path.
    final single =
        filters.length == 1 && searchTerms(filters.single.search).isEmpty;
    final seen = <String>{};
    final output = <T>[];
    final extras = <String>{};
    var uncertain = false;
    int? minExpiration;
    for (final filter in filters) {
      if (filter.limit != null && filter.limit! <= 0) {
        uncertain = true;
        continue;
      }
      // Own cap even when the client asks for no limit (limits.dart).
      final limit = filter.limit == null || filter.limit! > config.maxLimit
          ? config.maxLimit
          : filter.limit!;
      final sqlQuery = filterToSql(filter);
      // NIP-04/17: kind 4 only to the authenticated
      // author/recipient and kind 1059 only to its
      // authenticated recipient (p tag); to nobody else,
      // not even in broad filters.
      final (gate, gateParams) =
          _gates.privateGate(authenticated, kinds: filter.kinds);
      final (groupGate, groupGateParams) =
          _gates.groupsGate(hideGroups, hideGroupMetadata);
      // NIP-50: with search, relevance rules; without it,
      // date alone, so the ORDER BY comes from the index and
      // the LIMIT cuts without sorting every match
      // (sql_query.dart). With indexable terms the FTS JOIN
      // brings candidates through the trigram index and
      // orders by bm25; with only short terms the
      // occurrences expression over the scan remains, as
      // before.
      final matchFts = sqlQuery.matchFts;
      // Tag letters without search: drive the event_tags
      // (name, value, created_at DESC, event_id) index and
      // the order comes from there, cutting at the LIMIT
      // (sql_query.dart). The since/until bounds repeat on
      // event_tags.created_at so the index range uses them:
      // without the until one, an old until walked every
      // new match probing the event (43 ms of SQL with
      // 30,000 #t against 0.07 with the bound). The rest of
      // the conditions (kinds, authors, gates) filter over
      // the probed row; if another condition is far more
      // selective the planner may still drive from it,
      // since it is a plain JOIN. With several values there
      // is one branch per value (below): each cuts at
      // limit+1 walking its range, instead of materializing
      // every id of every value with the where's `IN` — #t
      // [topic, other] with 30,000 matches each and limit=50
      // took 735 ms over WebSocket, x10 values 825 ms
      // (external bench). With several letters
      // the rarest drives (driver_tag.dart) and the others
      // are probed by primary key (driver_tag.dart):
      // `#t + #p` materialized both letters' ids (98-333 ms
      // over WebSocket with 60,000 events,
      // an external bench). The cap on the driver's
      // values and on total parameters (each branch repeats
      // the rest of the query: large authors/gates/other
      // letters per branch would pass SQLite's variable
      // limit) leave the usual `IN` for oversized filters.
      final driver = sqlQuery.terms.isEmpty && sqlQuery.tagLetters.isNotEmpty
          ? drivingLetter(_prepared, sqlQuery.tagLetters,
              generation: knownGeneration)
          : null;
      final tagValues = driver?.$2 ?? const <String>[];
      final others = driver == null
          ? null
          : probeOtherLetters(sqlQuery.tagLetters, driver);
      final paramsPerBranch = sqlQuery.paramsWithoutTags.length +
          (others?.paramsJoins.length ?? 0) +
          (others?.whereParams.length ?? 0) +
          gateParams.length +
          groupGateParams.length +
          4;
      final byBranches =
          driver != null && tagValues.length * paramsPerBranch <= 30000;
      // Common tag but a rare/empty rest of the filter
      // (kinds[7] without that tag, an author with few
      // events): walking the tag probed the rest over its
      // 30,000 rows (39.5-77.7 ms over WebSocket returning
      // zero, an external bench). If the rest,
      // estimated by a bounded count, is rarer than the
      // driver, events drives through its index and the tag
      // is probed by primary key, sorting only the
      // candidates (restCountCap at most).
      final byRest = byBranches &&
          restRarerThanTag(_prepared, filter, driver, gate, gateParams,
              generation: knownGeneration);
      // Without tags or search, several kinds go by
      // branches just like tag values (sql_query.dart,
      // kindBranches): each branch walks (kind, created_at
      // DESC, id) and cuts at limit+1, instead of scanning
      // idx_events_created probing the kind row by row when
      // the requested kinds are old/scarce among the new
      // ones. With tags the driver above rules (the kind is
      // probed over the tag row) and with search the
      // window/FTS. Same total-parameter cap as the tag
      // branches.
      // Several authors without tags or search: the flat
      // query with INDEXED BY on the pubkey index (below),
      // not branches per author or per kind. The
      // `pubkey IN (?, ...)` with that index already cuts
      // per author at the LIMIT (SQLite enters per value
      // and the order temp B-tree only gathers limit+1 per
      // author: x100 prolific authors 0.41 ms of SQL), but
      // unforced, at x500 the planner flips to scanning
      // idx_events_created probing the pubkey row by row —
      // 58 ms of SQL returning 51 rows, against 2.45
      // forcing the index (external bench).
      // UNION ALL branches per author came out worse
      // (11.5 ms at x100: they materialize limit+1 rows per
      // author and sort the total). With several kinds this
      // wins over the kind branches: each author probes the
      // kind over its recent rows instead of walking other
      // people's new events probing the pubkey. The
      // accepted cost: a very old until no longer enters
      // through idx_events_created (x500: 0.40 -> 2.45 ms),
      // bounded by the number of authors.
      // One exact author needs the same forcing, with any
      // number of kinds: unforced with at most one kind,
      // the planner walks the (kind, created_at) index
      // probing the pubkey, so a feed for an author with
      // few or no events of that kind scans every event
      // of the kind (13,000 kind-1 events: author absent
      // ~4,256 us, author with 65 events asking limit 10
      // ~738, against ~24/~64 with no kind,
      // .tmp/bench_miss2352.dart). With several kinds the
      // kind branches below used to rule, but each branch
      // either re-walks the author's own rows probing its
      // kind -- a kind the author never writes makes its
      // branch scan the author's whole range before the
      // merge can serve a single row, and every losing
      // branch pays that scan again -- or walks its kind
      // range stepping heads that lose the merge. One
      // ordered walk of the pubkey index probing
      // `kind IN (...)` cuts at the LIMIT instead
      // (.tmp/bench_authkinds.dart, cold in process,
      // before/after AOT binaries alternated, sink
      // identical: one author kinds[1,6,7] limit 100
      // ~248-259 -> ~195-199 us dense, ~208-210 ->
      // ~134-136 with the author sparse among 200,
      // ~31 -> ~18-19 absent, ~4,106-4,141 -> ~189-191
      // for an author whose newest 6,000 events are kind
      // 7 over 200 kind-1 notes, ~6,049-6,141 ->
      // ~2,129-2,243 when almost all of the author's events
      // are another kind). The accepted cost is the one
      // already accepted for one kind and for several
      // authors: an author whose requested kinds are
      // buried under a flood of other kinds is scanned
      // past them, bounded by that author's own rows
      // instead of the whole kind ranges. With ids
      // exactAuthors is already false (sql_query.dart),
      // leaving the primary key as the entry.
      final authorsByIndex = !byBranches &&
          sqlQuery.terms.isEmpty &&
          sqlQuery.tagLetters.isEmpty &&
          sqlQuery.exactAuthors;
      final byKindBranches = !byBranches &&
          !authorsByIndex &&
          sqlQuery.terms.isEmpty &&
          sqlQuery.tagLetters.isEmpty &&
          sqlQuery.kindBranches.isNotEmpty &&
          sqlQuery.kindBranches.length *
                  (sqlQuery.paramsWithoutKinds.length +
                      gateParams.length +
                      groupGateParams.length +
                      2) <=
              30000;
      // Several exact authors: the flat query's
      // `pubkey IN (...)` enters per author and then sorts
      // every match in a temp B-tree before the LIMIT, with
      // the assembled payload riding in that B-tree, so a
      // 100-author feed assembled (and sorted) the payload
      // of all 1,300 matches to serve 101. Picking first —
      // the same WHERE and gates over (id, created_at)
      // alone, cut at limit+1, then the payload read once
      // by primary key for the survivors, like the branch
      // picked wrapper below — keeps the sort slim. A
      // VALUES join in place of the `IN` was measured first
      // and lost: the ephemeral IN index is not the cost
      // here, the payload in the sort is (.tmp/bench_in2.dart,
      // 13,000 kind-1 events, raw off: authors 100 limit 100
      // ~1,626 -> ~852 us, authors 500 ~3,113 -> ~1,784,
      // authors 32 ~1,009 -> ~599; VALUES forms slower than
      // both). One author stays flat: its index walk is
      // already ordered and cuts at the LIMIT, so picking
      // only added the outer probes (~180 -> ~261 us dense).
      // Exact ids pick too: at a few hundred ids the
      // planner enters through the primary key and sorts
      // every match with its payload riding the temp
      // B-tree, exactly the authors shape above, while at
      // ~800 ids it flips to walking the (created_at, id,
      // expiration) index covering and probing the IN set
      // -- assembling payloads only for the survivors, but
      // scanning the whole date index when the wanted ids
      // are old or absent, which is the usual thread-fetch
      // shape. Picking there lost while its inner query
      // was free to make the same flip (ids 1,000 limit
      // 100 ~4,283-4,589 flat against ~4,701-4,802 picked,
      // .tmp/bench_picked.dart); driving the inner query
      // from the wanted ids themselves (the json_each
      // expansion below) makes it probe one row per
      // wanted id instead, so picking now covers the
      // whole REQ range up to the maxFilterValues cap
      // of 1,000 ids, and only when the limit cuts.
      // Tags and search keep their own paths above, and
      // kinds or authors beside the ids keep the flat
      // query: with kinds[1] the planner already walks
      // the kind index covering probing the IN set, so
      // picking only added the outer probes (ids 500
      // kinds[1] limit 100 ~2,941-3,011 flat against
      // ~3,060-3,139 picked, .tmp/bench_ids2.dart).
      // The picked ids enter as one JSON array parameter
      // expanded by `json_each` and CROSS JOINed against
      // the primary key, not as the where's
      // `id IN (...)`: binding 1,000 parameters through
      // the FFI and materializing the IN list into an
      // ephemeral B-tree before probing was most of an
      // all-absent reply, while json_each binds once
      // and its rows probe the primary key directly,
      // CROSS JOIN pinning that order so the planner
      // can never flip to scanning events. A VALUES
      // co-routine of 1,000 bound rows -- the shape the
      // by-ids batch fetches above win with -- was
      // measured first here and lost about 2x on every
      // shape (ids 1,000 absent ~2,190-2,225 ->
      // ~4,030-4,361 us, same bench): inside the picked
      // subquery its constant rows cost far more than
      // the IN ephemeral index they replaced. The IN
      // list also deduplicated a repeated id for free;
      // json_each rows would probe it twice and serve
      // the event twice on the single-filter path, so
      // the batch is deduplicated in Dart first, and
      // the array literal is joined by hand instead of
      // jsonEncode (~67 against ~229 us at 1,000 ids,
      // .tmp/diag_enc.dart), safe because idsPicked
      // requires every id hex64 (_isHex64). Measured
      // cold in process, 20,000 kind-1 events,
      // before/after AOT binaries alternated x3, sink
      // identical (.tmp/bench_ids2.dart, 999 wanted ids
      // plus one unique absent id per query): ids 1,000
      // absent ~2,197-2,266 -> ~1,855-1,942 us/query,
      // ids 1,000 old ~3,308-3,451 -> ~2,998-3,132,
      // ids 1,000 spread ~3,568-3,627 -> ~3,429-3,448,
      // ids 500 ~1,865-1,922 -> ~1,696-1,715; ids 100
      // and ids 500 kinds[1] (flat path) unchanged.
      final idsPicked = sqlQuery.terms.isEmpty &&
          sqlQuery.tagLetters.isEmpty &&
          filter.kinds == null &&
          filter.authors == null &&
          filter.ids != null &&
          filter.ids!.length >= 128 &&
          filter.ids!.length <= 1000 &&
          limit < filter.ids!.length &&
          filter.ids!.every(_isHex64);
      final wantIds =
          idsPicked ? filter.ids!.toSet().toList() : const <String>[];
      // Many exact authors pick through json_each too,
      // like the ids above: the picked inner query's
      // `pubkey IN (?, ...)` binds every author through
      // the FFI and materializes the list into an
      // ephemeral B-tree before probing the pubkey index
      // per author, which is most of the reply when the
      // followed accounts are mostly absent from this
      // relay (the usual follow-list shape), while
      // json_each binds once and its rows probe the
      // index directly under CROSS JOIN. Present authors
      // pay the same index walk and sort either way.
      // The filter deduplicates authors at construction,
      // so no author probes twice; a non-hex author (the
      // array literal is hand-joined, as for ids), an
      // empty or oversized kinds list and fewer than 64
      // authors keep the IN picked path below, same
      // rows either way. Measured cold in process,
      // 20,000 kind-1 events over 1,000 authors,
      // before/after AOT binaries alternated x3, sink
      // identical (.tmp/bench_authors.dart, one unique
      // absent author per query): authors 100 limit 100
      // ~981-1,002 -> ~914-936 us/query, kinds[1]
      // ~929-942 -> ~851-882, authors 500 ~2,828-2,848
      // -> ~2,765-2,849, kinds[1] ~2,726-2,796 ->
      // ~2,656-2,679, authors 1,000 ~5,287-5,338 ->
      // ~5,238-5,276, kinds[1] ~5,087-5,158 ->
      // ~4,982-5,026, authors 1,000 absent
      // ~4,026-4,134 -> ~3,546-3,645; latest_100
      // control unchanged. A per-author cursor merge
      // and a date-index walk were measured first and
      // lost (cursor setup per author; the walk scans
      // the whole table when the authors are absent).
      final authorsPicked = authorsByIndex &&
          (filter.authors?.length ?? 0) >= 64 &&
          (filter.kinds == null ||
              (filter.kinds!.isNotEmpty && filter.kinds!.length <= 128)) &&
          filter.authors!.every(_isHex64);
      final byPicked =
          (authorsByIndex && (filter.authors?.length ?? 0) >= 2) || idsPicked;
      // The column shape for this filter, now that the
      // path is known: the slim flatShape on every
      // non-search path (flat, branch merge below, and the
      // picked wrapper's outer select, which orders by the
      // picked columns and needs neither id nor date of
      // its own), the full columns only on the search
      // window and its exact fallback.
      final flat =
          flatShape != null && sqlQuery.terms.isEmpty ? flatShape : null;
      final cols = flat?.columns ?? columns;
      final rowOf = flat?.fromRow ?? fromRow;
      final expirationRowOf = flat != null ? flat.expirationOf : expirationOf;
      final extraRowIdOf = flat?.extraIdOf ?? extraIdOf;
      // With another single-value letter, the JOIN against
      // its primary key goes between the driver and events
      // with the order fixed by CROSS JOIN
      // (driver_tag.dart): walk the driver, probe the other
      // letter and fetch the event only if it matches.
      // Without that JOIN the plain JOIN remains and the
      // planner chooses where to drive from. (The picked
      // exact ids build their own FROM below: json_each
      // over the wanted ids CROSS JOINed to the primary key,
      // which also keeps the planner from flipping to
      // the date-index walk it chose at ~800+ ids with
      // the IN list, scanning the whole table for old
      // or absent ids.)
      final from = matchFts != null
          ? 'events JOIN events_fts ON events_fts.rowid = events.rowid'
          : byBranches && others!.joins.isNotEmpty
              ? 'event_tags${others.joins} '
                  'CROSS JOIN events ON events.id = event_tags.event_id'
              : byBranches
                  ? 'events JOIN event_tags '
                      'ON event_tags.event_id = events.id'
                  : authorsByIndex
                      ? 'events INDEXED BY idx_events_pubkey_created'
                      : 'events';
      final order = matchFts != null
          ? 'bm25(events_fts) ASC, events.created_at DESC, events.id ASC'
          : byBranches
              ? 'event_tags.created_at DESC, event_tags.event_id ASC'
              : sqlQuery.relevance == null
                  ? 'created_at DESC, id ASC'
                  : '(${sqlQuery.relevance}) DESC, created_at DESC, id ASC';
      final where = !byBranches
          ? sqlQuery.where
          : '${sqlQuery.whereWithoutTags} AND event_tags.name = ? '
              'AND event_tags.value = ?'
              '${filter.since == null ? '' : ' AND event_tags.created_at >= ?'}'
              '${filter.until == null ? '' : ' AND event_tags.created_at <= ?'}'
              ' AND ${others!.where}';
      List<Object?> branchParams(String value) => [
            // The FROM parameters (other letters' JOIN) come
            // before the WHERE ones in the SQL text.
            ...others!.paramsJoins,
            ...sqlQuery.paramsWithoutTags,
            driver!.$1,
            value,
            if (filter.since != null) filter.since,
            if (filter.until != null) filter.until,
            ...others.whereParams,
            ...gateParams,
            ...groupGateParams,
            limit + 1,
          ];
      // With `search`, first the bounded recent window; the
      // exact one below remains for a rare/old term, where
      // ranking everything is cheap (see searchWindowRows).
      // Several kinds or tag values: one branch per kind or
      // value, each already ordered and cut at limit+1 —
      // enough because the first limit+1 of the total are
      // among the first limit+1 of their branch, so the
      // `hasMore` hint below still holds as is. Up to
      // _maxMergeBranches branches merge lazily in Dart
      // (_mergeBranches): each branch is a cursor stepped
      // only when its head wins, so the payload is
      // assembled once, for the limit+1 survivors plus one
      // head per branch, and neither the UNION sort nor
      // the primary-key re-read of the survivors happens.
      // The picked wrapper it replaces (branches carry
      // (id, created_at), cut on those, payload read once
      // by primary key) still cost about twice kinds[1]
      // alone on a cold kinds[1,6,7] feed; merging every
      // branch row in Dart instead assembled limit+1
      // payloads per branch and lost when every kind was
      // dense. Cold in process, before/after AOT binaries
      // alternated, sink identical (.tmp/bench_multi.dart,
      // 2,000 kind-1 events; dense variant with 2,000 of
      // each of kinds 1/6/7): kinds[1,6,7] limit 100
      // ~379-402 -> ~242-281 us sparse and ~469-493 ->
      // ~300-343 dense, limit 500 ~1,524-1,621 ->
      // ~996-1,111 sparse and ~2,190-2,216 -> ~1,120-1,137
      // dense, two tag values limit 100 ~539-550 ->
      // ~414-420. The gates run inside the
      // branches exactly as before. Kind branches are
      // disjoint (an event has one kind, Filter dedupes
      // kinds), so they merge without dedup; tag branches
      // dedup by id, an event carrying two accepted values
      // coming once. More branches than the merge cap and
      // the byRest path keep the picked wrapper: branches
      // carry only (id, created_at), the cut happens on
      // those, and the payload is read once, by primary
      // key, for the survivors.
      String picked(String branches, {bool group = true}) =>
          'SELECT $cols FROM events JOIN ('
          'SELECT id, created_at FROM ($branches) '
          '${group ? 'GROUP BY id ' : ''}'
          'ORDER BY created_at DESC, id ASC LIMIT ?) picked '
          'ON picked.id = events.id '
          'ORDER BY picked.created_at DESC, picked.id ASC';
      final mergeKinds =
          byKindBranches && sqlQuery.kindBranches.length <= _maxMergeBranches;
      final mergeTags = !byRest &&
          byBranches &&
          tagValues.length > 1 &&
          tagValues.length <= _maxMergeBranches;
      // Overlapping tag values: an event carrying two of
      // them steps as a head in both branches, so the
      // losing copy pays the events join and the whole
      // payload assembly only to be deduped away (half the
      // events carrying both values, limit 100: ~390 us
      // against ~263 disjoint, .tmp/bench_tagexcl.dart).
      // Slim branches plus a payload refetch, a CASE stub
      // and a per-winner primary-key fetch were all
      // measured and lost (.tmp/bench_tagvariants.dart);
      // what wins is assigning each event to the first
      // value it carries: later branches exclude events
      // carrying an earlier value (NOT EXISTS on the
      // event_tags primary key), so no duplicate head is
      // ever stepped. The exclusion probe costs ~0.9 us
      // per candidate, which loses when the values are
      // disjoint, so a peek decides: how many of the
      // second value's newest eight events also carry the
      // first, counted once and cached
      // under the database generation like the rarity
      // counts, so a repeated feed pays a hash lookup, not
      // the peek. Two or more of eight is past the
      // break-even overlap (~20%: probe per candidate
      // against join plus payload per duplicate). The
      // peek ignores since/until and the rest of the
      // filter -- a heuristic only, both merges answer
      // the same rows. Without a known generation (the
      // reader pool) the plain merge runs, as before.
      // Each excluding branch walks at most twice
      // limit+1 candidates of its value before the
      // exclusion and the rest of the filter, so a value
      // whose events nearly all carry an earlier one
      // cannot scan its whole range; if that cap could
      // hide a row behind the merged tail, _mergeBranches
      // says so and the plain merge redoes the reply.
      // With another letter beside the driver, its probe
      // references the candidate walk instead of
      // event_tags (probeOtherLetters driverRef), so the
      // exclusion covers `#t[a, b] + #p[x]` too: the
      // duplicate heads there paid the other letter's
      // probe, the events join and the payload assembly
      // only to be deduped away (half the events carrying
      // both values and the p, cold in process, 20,000
      // events, before/after AOT binaries alternated x3,
      // sink identical, .tmp/bench_tag2.dart: limit 100
      // ~623-628 -> ~517-533 us/query, limit 500
      // ~3,190-3,205 -> ~2,631-2,734; single-letter,
      // disjoint and latest_100 controls unchanged).
      List<Row>? mergeTagBranches({required bool exclude}) {
        final plainSql = 'SELECT $cols, event_tags.created_at AS _merge_date '
            'FROM $from '
            'WHERE $where AND $gate AND $groupGate '
            'ORDER BY $order LIMIT ?';
        if (!exclude) {
          return _mergeBranches(
            [for (final _ in tagValues) plainSql],
            [for (final value in tagValues) branchParams(value)],
            limit: limit,
            idOfRow: flat?.extraIdOf ?? (f) => f.columnAt(0) as String,
            dedup: true,
          );
        }
        final cap = 2 * (limit + 1);
        final bounds = '${filter.since == null ? '' : ' AND created_at >= ?'}'
            '${filter.until == null ? '' : ' AND created_at <= ?'}';
        final boundParams = [
          if (filter.since != null) filter.since,
          if (filter.until != null) filter.until,
        ];
        // The other letters probe the candidate walk:
        // their JOINs sit between it and events, so an
        // event failing another letter is never fetched,
        // exactly as on the plain branch.
        final othersCand = probeOtherLetters(sqlQuery.tagLetters, driver!,
            driverRef: 'cand');
        return _mergeBranches(
          [
            plainSql,
            for (var i = 1; i < tagValues.length; i++)
              'SELECT $cols, cand.created_at AS _merge_date '
                  'FROM (SELECT event_id, created_at FROM event_tags '
                  'WHERE name = ? AND value = ?$bounds '
                  'ORDER BY created_at DESC, event_id ASC LIMIT ?) cand'
                  '${othersCand.joins} '
                  'CROSS JOIN events ON events.id = cand.event_id '
                  'WHERE ${sqlQuery.whereWithoutTags} '
                  'AND ${othersCand.where} '
                  'AND $gate AND $groupGate '
                  'AND NOT EXISTS (SELECT 1 FROM event_tags excl '
                  'WHERE excl.event_id = cand.event_id '
                  'AND excl.name = ? AND excl.value IN '
                  '(${List.filled(i, '?').join(', ')})) '
                  'ORDER BY cand.created_at DESC, cand.event_id ASC '
                  'LIMIT ?',
          ],
          [
            branchParams(tagValues.first),
            for (var i = 1; i < tagValues.length; i++)
              [
                driver.$1,
                tagValues[i],
                ...boundParams,
                cap,
                ...othersCand.paramsJoins,
                ...sqlQuery.paramsWithoutTags,
                ...othersCand.whereParams,
                ...gateParams,
                ...groupGateParams,
                driver.$1,
                ...tagValues.sublist(0, i),
                limit + 1,
              ],
          ],
          limit: limit,
          idOfRow: flat?.extraIdOf ?? (f) => f.columnAt(0) as String,
          dedup: true,
          // The last candidate each capped branch may have
          // scanned: beyond it, an excluded branch could
          // still hold a row the cap hid.
          capBoundaries: [
            null,
            for (var i = 1; i < tagValues.length; i++)
              (
                'SELECT created_at, event_id FROM event_tags '
                    'WHERE name = ? AND value = ?$bounds '
                    'ORDER BY created_at DESC, event_id ASC '
                    'LIMIT 1 OFFSET ?',
                [driver.$1, tagValues[i], ...boundParams, cap - 1],
              ),
          ],
        );
      }

      final excludeOverlap = mergeTags &&
          knownGeneration != null &&
          _prepared.tagValueOverlap(driver.$1, tagValues[0], tagValues[1],
                  generation: knownGeneration) >=
              2;
      // Present-author feed, no gate left to apply (gate
      // and groupGate both '1': public kinds and no
      // hidden groups, or the private switch off, the
      // only way a no-kinds filter gets gate '1'): the
      // picked inner query scans every match of every
      // author slim and sorts it to serve limit+1, so a
      // follow list that IS most of this relay pays for
      // its whole history per reply. Walking a date
      // index newest-first and testing the author (and
      // kind) set in Dart serves the same cut after
      // stepping only until limit+1 matches, but scans
      // the whole range when the authors are absent,
      // which is why _authorDateWalk probes the newest
      // 32 candidates first and only walks when at least
      // 9 of them match, capped at 8 candidates per
      // served row with a picked redo past the cap. One
      // kind walks its (kind, created_at) index; several
      // kinds or none walk (created_at) testing the kind
      // per row, so a private kind in the list (gate
      // never '1' then) or beside it (kind test) and
      // hidden groups (groupGate) never take the walk.
      // Same rows, order, cut, more hint and expiration
      // either way; the probe is the only cost when it
      // declines.
      final walked = authorsPicked &&
              gate == '1' &&
              groupGate == '1' &&
              limit >= 20
          ? _authorDateWalk(
              filter: filter,
              limit: limit,
              cols: cols,
              now: sqlQuery.params.first as int)
          : null;
      final List<Row> rows = walked ??
          (mergeKinds
              ? _mergeBranches(
              [
                for (final _ in sqlQuery.kindBranches)
                  'SELECT $cols, events.created_at AS _merge_date '
                      'FROM events '
                      'WHERE ${sqlQuery.whereWithoutKinds} '
                      'AND kind = ? '
                      'AND $gate AND $groupGate '
                      'ORDER BY created_at DESC, id ASC '
                      'LIMIT ?'
              ],
              [
                for (final kind in sqlQuery.kindBranches)
                  [
                    ...sqlQuery.paramsWithoutKinds,
                    kind,
                    ...gateParams,
                    ...groupGateParams,
                    limit + 1,
                  ],
              ],
              limit: limit,
              idOfRow: flat?.extraIdOf ?? (f) => f.columnAt(0) as String,
              dedup: false,
            )!
          : mergeTags
              ? mergeTagBranches(exclude: excludeOverlap) ??
                  mergeTagBranches(exclude: false)!
              : (sqlQuery.terms.isEmpty
                      ? null
                      : _window.searchWindowRows(
                          columns: columns,
                          query: sqlQuery,
                          gate: gate,
                          gateParams: gateParams,
                          groupGate: groupGate,
                          groupGateParams: groupGateParams,
                          limit: limit,
                        )) ??
                  (byRest
                      ? _prepared.selectPrepared(
                          // CROSS JOIN: events first, so it enters
                          // through the rest's index (kind/pubkey/PK)
                          // and probes the driver by its primary key;
                          // the other letters just as when walking
                          // the tag. An event with two driver values
                          // comes twice: GROUP BY id leaves it once,
                          // sorting only the rest's candidates.
                          picked('SELECT events.id AS id, '
                              'events.created_at AS created_at FROM events '
                              'CROSS JOIN event_tags '
                              'ON event_tags.event_id = events.id '
                              'AND event_tags.name = ? AND event_tags.value IN '
                              '(${List.filled(tagValues.length, '?').join(', ')})'
                              '${others!.joins} '
                              'WHERE ${sqlQuery.whereWithoutTags} AND ${others.where} '
                              'AND $gate AND $groupGate'),
                          [
                            driver.$1,
                            ...tagValues,
                            ...others.paramsJoins,
                            ...sqlQuery.paramsWithoutTags,
                            ...others.whereParams,
                            ...gateParams,
                            ...groupGateParams,
                            limit + 1,
                          ],
                        )
                      : byKindBranches
                          ? _prepared.selectPrepared(
                              picked(
                                  [
                                    for (final _ in sqlQuery.kindBranches)
                                      'SELECT * FROM (SELECT id, created_at '
                                          'FROM events '
                                          'WHERE ${sqlQuery.whereWithoutKinds} '
                                          'AND kind = ? '
                                          'AND $gate AND $groupGate '
                                          'ORDER BY created_at DESC, id ASC '
                                          'LIMIT ?)',
                                  ].join(' UNION ALL '),
                                  group: false),
                              [
                                for (final kind in sqlQuery.kindBranches) ...[
                                  ...sqlQuery.paramsWithoutKinds,
                                  kind,
                                  ...gateParams,
                                  ...groupGateParams,
                                  limit + 1,
                                ],
                                limit + 1,
                              ],
                            )
                          : byBranches && tagValues.length > 1
                              ? _prepared.selectPrepared(
                                  picked([
                                    for (final _ in tagValues)
                                      'SELECT * FROM (SELECT '
                                          'event_tags.event_id AS id, '
                                          'event_tags.created_at AS created_at '
                                          'FROM $from '
                                          'WHERE $where AND $gate AND $groupGate '
                                          'ORDER BY $order LIMIT ?)',
                                  ].join(' UNION ALL ')),
                                  [
                                    for (final value in tagValues)
                                      ...branchParams(value),
                                    limit + 1,
                                  ],
                                )
                              : idsPicked
                                  ? _prepared.selectPrepared(
                                      'SELECT $cols FROM '
                                      '(SELECT events.id AS id, '
                                      'events.created_at AS created_at '
                                      // The subquery renames the
                                      // value: json_each carries
                                      // its own `id` column,
                                      // which would make the
                                      // private gate's
                                      // unqualified `id IN
                                      // (SELECT ...)` ambiguous.
                                      'FROM (SELECT value AS wid '
                                      'FROM json_each(?)) want '
                                      'CROSS JOIN events '
                                      'ON events.id = want.wid '
                                      'WHERE (+events.expiration IS NULL '
                                      'OR events.expiration >= ?)'
                                      '${filter.since == null ? '' : ' AND events.created_at >= ?'}'
                                      '${filter.until == null ? '' : ' AND events.created_at <= ?'} '
                                      'AND $gate AND $groupGate '
                                      'ORDER BY events.created_at DESC, '
                                      'events.id ASC LIMIT ?) picked '
                                      // CROSS JOIN pins picked
                                      // first: left free, the
                                      // planner scanned every
                                      // event probing an
                                      // automatic index on
                                      // picked (~2x slower
                                      // all-absent, same bench).
                                      'CROSS JOIN events '
                                      'ON picked.id = events.id '
                                      'ORDER BY picked.created_at DESC, '
                                      'picked.id ASC',
                                      [
                                        // Hand-joined JSON array
                                        // of hex64 ids (see
                                        // idsPicked above).
                                        '["${wantIds.join('","')}"]',
                                        // The expiration bound
                                        // (now) filterToSql put
                                        // first in its params.
                                        sqlQuery.params.first,
                                        if (filter.since != null) filter.since,
                                        if (filter.until != null) filter.until,
                                        ...gateParams,
                                        ...groupGateParams,
                                        limit + 1,
                                      ],
                                    )
                                  : authorsPicked
                                      ? _prepared.selectPrepared(
                                          'SELECT $cols FROM '
                                          '(SELECT events.id AS id, '
                                          'events.created_at AS created_at '
                                          // The subquery renames the
                                          // value, as for ids: the
                                          // gates' unqualified id,
                                          // kind and pubkey then
                                          // name events alone.
                                          'FROM (SELECT value AS wpk '
                                          'FROM json_each(?)) want '
                                          'CROSS JOIN events '
                                          'INDEXED BY '
                                          'idx_events_pubkey_created '
                                          'ON events.pubkey = want.wpk '
                                          'WHERE (+events.expiration '
                                          'IS NULL OR '
                                          'events.expiration >= ?)'
                                          '${filter.kinds == null ? '' : ' AND events.kind IN (${List.filled(filter.kinds!.length, '?').join(', ')})'}'
                                          '${filter.since == null ? '' : ' AND events.created_at >= ?'}'
                                          '${filter.until == null ? '' : ' AND events.created_at <= ?'} '
                                          'AND $gate AND $groupGate '
                                          'ORDER BY events.created_at '
                                          'DESC, events.id ASC '
                                          'LIMIT ?) picked '
                                          'CROSS JOIN events '
                                          'ON picked.id = events.id '
                                          'ORDER BY picked.created_at '
                                          'DESC, picked.id ASC',
                                          [
                                            // Hand-joined JSON array
                                            // of hex64 authors (see
                                            // authorsPicked above).
                                            '["${filter.authors!.join('","')}"]',
                                            sqlQuery.params.first,
                                            if (filter.kinds != null)
                                              ...filter.kinds!,
                                            if (filter.since != null)
                                              filter.since,
                                            if (filter.until != null)
                                              filter.until,
                                            ...gateParams,
                                            ...groupGateParams,
                                            limit + 1,
                                          ],
                                        )
                                      : byPicked
                                          ? _prepared.selectPrepared(
                                              'SELECT $cols FROM events JOIN '
                                              '(SELECT id, created_at FROM $from '
                                              'WHERE $where AND $gate '
                                              'AND $groupGate '
                                              'ORDER BY created_at DESC, id ASC '
                                              'LIMIT ?) picked '
                                              'ON picked.id = events.id '
                                              'ORDER BY picked.created_at DESC, '
                                              'picked.id ASC',
                                              [
                                                ...sqlQuery.params,
                                                ...gateParams,
                                                ...groupGateParams,
                                                limit + 1,
                                              ],
                                            )
                                          : _prepared.selectPrepared(
                                              'SELECT $cols FROM $from WHERE $where AND $gate '
                                              'AND $groupGate '
                                              '${matchFts == null ? '' : 'AND events_fts MATCH ? '}'
                                              'ORDER BY $order LIMIT ?',
                                              byBranches
                                                  ? branchParams(
                                                      tagValues.single)
                                                  : [
                                                      ...sqlQuery.params,
                                                      ...gateParams,
                                                      ...groupGateParams,
                                                      if (matchFts != null)
                                                        matchFts,
                                                      if (matchFts == null)
                                                        ...sqlQuery
                                                            .relevanceParams,
                                                      limit + 1,
                                                    ],
                                            )));
      // One pass over the rows: the earliest expiration
      // (served rows and the extra one alike) and the
      // served rows themselves. A separate expiration
      // pass plus rows.take(limit) walked the result set
      // twice more per cold reply.
      final served = rows.length > limit ? limit : rows.length;
      for (var i = 0; i < rows.length; i++) {
        final f = rows[i];
        if (expirationRowOf != null) {
          final expiration = expirationRowOf(f);
          if (expiration != null &&
              (minExpiration == null || expiration < minExpiration)) {
            minExpiration = expiration;
          }
        }
        if (i < served) {
          final e = rowOf(f);
          if (single || seen.add(idOf(e))) output.add(e);
        }
      }
      if (rows.length > limit) {
        extras.add(extraRowIdOf?.call(rows[limit]) ??
            rows[limit].columnAt(0) as String);
      }
    }
    if (!single && !filters.any((f) => searchTerms(f.search).isNotEmpty)) {
      output.sort((a, b) {
        final c = dateOf(b).compareTo(dateOf(a));
        return c != 0 ? c : idOf(a).compareTo(idOf(b));
      });
    }
    final bool? hasMore;
    if (single ? extras.isNotEmpty : extras.any((id) => !seen.contains(id))) {
      hasMore = true;
    } else if (extras.isNotEmpty || uncertain) {
      hasMore = null;
    } else {
      hasMore = false;
    }
    return (events: output, hasMore: hasMore, minExpiration: minExpiration);
  }

  /// The present-author date walk behind the walked
  /// reply in [_queryWithMore]: probe the newest 32
  /// candidates (within the since/until bounds) and,
  /// when at least 9 of them are unexpired events of
  /// the wanted authors and kinds, step a date index
  /// in Dart testing the author and kind sets until
  /// limit+1 matches are collected, then read the
  /// payload once by primary key for those survivors
  /// in walk order. One kind steps its (kind,
  /// created_at DESC, id) index, where every candidate
  /// already has the kind; several kinds or none step
  /// (created_at DESC, id) and test the kind per row,
  /// the probe counting only full matches, so a feed
  /// diluted by other kinds declines like a sparse
  /// one. Null -- the picked path redoes the reply --
  /// when the probe declines, when 8 candidates per
  /// served row step past without filling the cut
  /// (the density collapsed below the probe: the waste
  /// is bounded by that cap), or when a survivor id is
  /// not hex64 (the payload fetch hand-joins the ids
  /// into a json_each literal, as the picked paths do;
  /// a direct-written non-hex id keeps the picked
  /// rows). A walk that exhausts its range under the
  /// cap is exact however few matches it found, and a
  /// filled cut is exact because candidates step in
  /// reply order. The caller guarantees gates that
  /// admit everything, so author, kind, bounds and
  /// expiration are the whole filter; the probe
  /// ignores nothing else. Measured cold in process,
  /// 20,000 kind-1 events over 1,000 authors spread
  /// across the recency cycle, before/after AOT
  /// binaries alternated x3 under parallel load, sink
  /// identical (.tmp/bench_authors.dart, one unique
  /// absent author per query): authors 1,000 kinds[1]
  /// limit 100 ~5,192-10,545 -> ~5,042-6,817 us/query
  /// and limit 500 ~12,572-16,340 -> ~7,037-10,026,
  /// authors 500 kinds[1] limit 100 ~3,579-4,553 ->
  /// ~3,340-4,539 and limit 500 ~9,259-10,413 ->
  /// ~7,898-9,542; authors 250/100 (probe declines),
  /// 1,000 absent and the latest_100 control within
  /// the load noise. The picked inner query alone was
  /// ~2,123 us at 1,000 authors against ~143 stepping
  /// its 101 candidates (.tmp/diag_walk2.dart).
  /// A SQL walk testing membership through json_each
  /// was measured first and lost to stepping in Dart:
  /// building the author set inside SQLite per query
  /// cost ~960 us at 1,000 authors for 101 candidates
  /// against ~143 stepping them (.tmp/diag_walk.dart,
  /// .tmp/diag_walk2.dart). Several kinds or none on
  /// (created_at), same method (.tmp/bench_authors2.dart,
  /// 20,000 seeded events of kinds 1/6/7/30023 over 1,000
  /// authors): authors 1,000 kinds[1,6,7] limit 100
  /// ~5,019-7,437 -> ~3,089-4,748 us/query and limit
  /// 500 ~7,759-11,941 -> ~5,401-8,164, authors 500
  /// kinds[1,6,7] limit 100 ~2,742-4,159 ->
  /// ~1,899-2,822 (limit 500 unchanged), authors 1,000
  /// no kinds with the private switch off limit 100
  /// ~4,786-7,003 -> ~3,062-4,392 and limit 500
  /// ~7,377-10,366 -> ~5,129-6,537; sparse 250, absent,
  /// no-kinds private-on, kinds[1] and latest_100
  /// controls within the load noise.
  List<Row>? _authorDateWalk(
      {required Filter filter,
      required int limit,
      required String cols,
      required int now}) {
    final authors = filter.authors!.toSet();
    final kinds = filter.kinds?.toSet();
    final single = kinds != null && kinds.length == 1;
    final index = single ? 'idx_events_kind_created' : 'idx_events_created';
    final conditions = [
      if (single) 'kind = ?',
      if (filter.since != null) 'created_at >= ?',
      if (filter.until != null) 'created_at <= ?',
    ];
    final where =
        conditions.isEmpty ? '' : ' WHERE ${conditions.join(' AND ')}';
    final boundParams = <Object?>[
      if (single) kinds.single,
      if (filter.since != null) filter.since,
      if (filter.until != null) filter.until,
    ];
    bool match(Row row, int at) =>
        authors.contains(row.columnAt(at)) &&
        (kinds == null || kinds.contains(row.columnAt(at + 1))) &&
        (row.columnAt(at + 2) == null || (row.columnAt(at + 2) as int) >= now);
    final probe = _prepared.statementFor(
        'SELECT pubkey, kind, expiration FROM events '
        'INDEXED BY $index$where '
        'ORDER BY created_at DESC, id ASC LIMIT 32');
    var stepped = 0;
    var matches = 0;
    try {
      final cursor = probe.selectCursor(boundParams);
      while (cursor.moveNext()) {
        stepped++;
        if (match(cursor.current, 0)) matches++;
      }
    } finally {
      probe.reset();
    }
    // Under 9 of 32 the expected stepping passes the
    // picked scan it replaces; a range shorter than
    // the probe is exhausted either way and the walk
    // below is exact and short.
    if (stepped == 32 && matches < 9) return null;
    final cap = 8 * (limit + 1);
    final walk = _prepared.statementFor(
        'SELECT id, pubkey, kind, expiration FROM events '
        'INDEXED BY $index$where '
        'ORDER BY created_at DESC, id ASC LIMIT ?');
    final ids = <String>[];
    stepped = 0;
    try {
      final cursor = walk.selectCursor([...boundParams, cap]);
      while (ids.length <= limit && cursor.moveNext()) {
        stepped++;
        final row = cursor.current;
        if (match(row, 1)) ids.add(row.columnAt(0) as String);
      }
    } finally {
      walk.reset();
    }
    if (ids.length <= limit && stepped == cap) return null;
    if (ids.isEmpty) return const [];
    if (!ids.every(_isHex64)) return null;
    final rows = _prepared.selectPrepared(
        'SELECT $cols FROM '
        '(SELECT key, value AS wid FROM json_each(?)) want '
        'CROSS JOIN events ON events.id = want.wid '
        'ORDER BY want.key',
        ['["${ids.join('","')}"]']);
    return rows.length == ids.length ? rows : null;
  }

  /// Branches merged lazily in Dart instead of by the
  /// picked SQL wrapper: past this many, one head payload
  /// per branch plus the per-row head scan stop paying
  /// against the wrapper's sort and primary-key re-read,
  /// and the wrapper keeps those shapes.
  static const _maxMergeBranches = 16;

  // K-way merge of branch cursors sharing one SQL shape
  // (the kind or tag value is a parameter), each branch
  // already ordered by created_at descending, id
  // ascending and cut at limit+1 in SQL. A cursor is
  // stepped only when its head is taken, so a branch
  // whose rows all lose to newer ones costs its head
  // alone and the payload columns are assembled for the
  // limit+1 merged rows plus one head per branch, never
  // limit+1 per branch. The merge key rides as the last
  // selected column (`_merge_date`, the date the branch
  // ordered by: events.created_at for kinds,
  // event_tags.created_at for tag values, exactly the
  // picked wrapper's ordering date); [idOfRow] reads the
  // tie-break id from the row (the id column, or the
  // assembled bytes on the slim shape). With [dedup] an
  // id already merged is skipped without counting toward
  // the cut, as the wrapper's GROUP BY id did; the copies
  // of one event share its merge date (event_tags stores
  // the event's created_at) and id, so they land adjacent
  // in the merged order and comparing against the last
  // merged id replaces a set of every id seen. Kind
  // branches are disjoint and skip the check. Every
  // statement is reset before returning, stepped or not,
  // so no cursor holds a read snapshot into the next
  // query. Returns at most limit+1 rows, the extra one
  // behind the caller's `more` hint. Branches may carry
  // different SQL (the excluding tag branches above);
  // equal shapes still get one statement per slot.
  // [capBoundaries] holds, per branch, a probe for the
  // last candidate a capped branch may have scanned:
  // when that candidate exists and ranks ahead of the
  // merged tail (or the merge never filled), a row the
  // cap hid could belong in the reply, so null comes
  // back and the caller redoes the merge uncapped.
  // A boundary at or behind the tail hides nothing:
  // every unscanned candidate ranks behind it too.
  List<Row>? _mergeBranches(List<String> sqls, List<List<Object?>> branchParams,
      {required int limit,
      required String Function(Row) idOfRow,
      required bool dedup,
      List<(String, List<Object?>)?> capBoundaries = const []}) {
    // One statement per slot; equal shapes share the
    // cached list, looked up once per distinct SQL --
    // hashing the long branch SQL per slot cost the
    // disjoint tag feed several us a query. Equal
    // shapes arrive consecutive (kind branches, the
    // plain tag branches); the excluding branches each
    // carry their own SQL.
    final statements = <PreparedStatement>[];
    String? lastSql;
    var lastList = const <PreparedStatement>[];
    var slot = 0;
    for (final sql in sqls) {
      if (sql != lastSql) {
        lastSql = sql;
        slot = 0;
        lastList = _prepared.branchStatements(sql, 1);
      }
      if (slot >= lastList.length) {
        lastList = _prepared.branchStatements(sql, slot + 1);
      }
      statements.add(lastList[slot++]);
    }
    try {
      final cursors = [
        for (var i = 0; i < branchParams.length; i++)
          statements[i].selectCursor(branchParams[i])
      ];
      // Head of each branch: (merge date, id, row), null
      // once the branch is exhausted. The date is the
      // last column; columnNames is reliable after the
      // first step, which is also when a head exists, and
      // every branch shares the shape, so its index is
      // read once instead of per row.
      var dateColumn = -1;
      (int, String, Row)? head(int i) {
        final cursor = cursors[i];
        if (!cursor.moveNext()) return null;
        final row = cursor.current;
        if (dateColumn < 0) {
          dateColumn = cursor.columnNames.length - 1;
        }
        return (row.columnAt(dateColumn) as int, idOfRow(row), row);
      }

      final heads = [for (var i = 0; i < cursors.length; i++) head(i)];
      final stepped = capBoundaries.isEmpty
          ? const <int>[]
          : [for (final h in heads) h == null ? 0 : 1];
      final rows = <Row>[];
      String? lastId;
      var tailDate = 0;
      var tailId = '';
      while (rows.length <= limit) {
        var best = -1;
        for (var i = 0; i < heads.length; i++) {
          final h = heads[i];
          if (h == null) continue;
          if (best < 0) {
            best = i;
            continue;
          }
          final b = heads[best]!;
          if (h.$1 > b.$1 || (h.$1 == b.$1 && h.$2.compareTo(b.$2) < 0)) {
            best = i;
          }
        }
        if (best < 0) break;
        final taken = heads[best]!;
        heads[best] = head(best);
        if (heads[best] != null && stepped.isNotEmpty) stepped[best]++;
        if (!dedup || taken.$2 != lastId) {
          lastId = taken.$2;
          tailDate = taken.$1;
          tailId = taken.$2;
          rows.add(taken.$3);
        }
      }
      for (var i = 0; i < capBoundaries.length; i++) {
        final boundary = capBoundaries[i];
        if (boundary == null) continue;
        // A pending head ranks behind the merged tail and
        // ahead of every unscanned candidate, and a branch
        // that stepped limit+1 rows already contributed
        // that many unique rows ahead of anything beyond
        // the cap: only an exhausted short branch can hide
        // a row, so only it pays the boundary probe.
        if (heads[i] != null || stepped[i] > limit) continue;
        final found = _prepared.selectPrepared(boundary.$1, boundary.$2).rows;
        if (found.isEmpty) continue;
        final date = found.first[0] as int;
        final id = found.first[1] as String;
        if (rows.length <= limit ||
            tailDate < date ||
            (tailDate == date && tailId.compareTo(id) > 0)) {
          return null;
        }
      }
      return rows;
    } finally {
      for (var i = 0; i < branchParams.length; i++) {
        statements[i].reset();
      }
    }
  }
}
