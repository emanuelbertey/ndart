/// Exact NIP-45 counts with a cache keyed by the database
/// generation, the NIP-67 `auth` hint and records for
/// NIP-77 negentropy.
library;

import 'dart:convert';

import 'cache_lru.dart';
import 'hot_cache_key.dart';
import 'sql_query.dart';
import 'filter.dart';
import 'limits.dart' show expiredPurgeBatch;
import 'sqlite_gates.dart';
import 'relay_config.dart';
import 'sqlite_prepared.dart';
import 'driver_tag.dart';
import 'records_concat.dart';

/// Exact counts and existence checks over the stored events:
/// NIP-45 COUNT, the NIP-67 `auth` hint and the
/// (created_at, id) records NIP-77 negentropy reconciles.
/// Results respect the same privacy gates as regular queries:
/// private kinds are only visible to their authenticated
/// owners and private NIP-29 groups stay hidden.
class SqliteCounts {
  /// Creates the counter over the prepared statements and
  /// privacy gates; [config] defaults to the relay-wide
  /// configuration.
  SqliteCounts(
    this._prepared,
    this._gates,
    this._purgeExpired, [
    RelayConfig? config,
  ]) : config = config ?? RelayConfig.current;

  /// The relay configuration; its count-cache budget
  /// (counts_mb) bounds this cache, with LRU eviction by
  /// estimated bytes.
  final RelayConfig config;

  late final _countsCache = CacheLruBytes<Object, (int, int, int)>(
    byteBudget: config.countBytes,
    // Key (translated query, or the big-list object key's
    // parts) + 3 integers + overhead.
    estimateBytes: (key, _) =>
        (key is String ? key.length : (key as _BigCountKey).approxBytes) + 64,
  );

  final PreparedStatements _prepared;
  final SqliteGates _gates;
  final int Function([int?, int?]) _purgeExpired;

  // Exact-count cache keyed by (query, gates, hidden
  // groups), valid only while the database has not changed:
  // the generation is SQLite's (total_changes,
  // data_version). total_changes counts every write on this
  // connection (save, deletion, vanish, NIP-86 RPC, NIP-29
  // group, NIP-40 purge, FTS triggers and even the hidden
  // groups' temporary table, which is therefore
  // materialized before reading it) and data_version
  // changes if another connection wrote to the same
  // database. Any write invalidates everything without
  // having to remember it on every path that touches
  // `events`; a write that does not affect the count only
  // costs a miss. Bounded by its MB budget (counts_mb)
  // with LRU eviction by bytes: varying filters does not
  // make it grow.

  /// NIP-45: how many stored events match [filters] (OR
  /// between filters, without duplicates). The count is exact,
  /// never approximated, and a filter's `limit` does not cap
  /// it: the limit bounds how many events are returned, and
  /// here none are. Expired events (NIP-40) are purged first.
  /// [authenticated] are the pubkeys authenticated on the
  /// connection, whose private events may be counted;
  /// [hideGroups] and [hideGroupMetadata] are the
  /// private NIP-29 groups to hide. Repeating the same count
  /// with no writes in between is served from a cache that any
  /// database write invalidates.
  int count(
    List<Filter> filters, {
    Set<String> authenticated = const {},
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
  }) {
    // One purge batch; the count filters expiration in SQL
    // anyway (sql_query.dart).
    _purgeExpired(null, expiredPurgeBatch);
    if (filters.isEmpty) return 0;
    final k = _countKey(
      filters,
      authenticated: authenticated,
      hideGroups: hideGroups,
      hideGroupMetadata: hideGroupMetadata,
    );
    var (changes, version) = _prepared.generation();
    final cached = _countsCache[k.key];
    if (cached != null && cached.$1 == changes && cached.$2 == version) {
      return cached.$3;
    }
    // A big-list key arrives without its translation (see
    // _countKey): build it now, on the miss that needs it.
    // Materializing the hidden groups writes the temp
    // table, which moves total_changes, so the generation
    // the entry is saved under is re-read after it -- the
    // same value the small path reads after materializing
    // inside _countKey. Only this connection's own temp
    // writes can have moved it; the purge already ran.
    final t =
        k.translation ??
        _translate(
          filters,
          authenticated: authenticated,
          hideGroups: hideGroups,
          hideGroupMetadata: hideGroupMetadata,
        );
    if (k.translation == null) {
      (changes, version) = _prepared.generation();
    }
    final queries = t.queries;
    final gate = t.gate;
    final gateParams = t.gateParams;
    final groupGate = t.groupGate;
    final groupGateParams = t.groupGateParams;
    final (where, whereParams, branches) = _whereForFilters(
      filters,
      queries,
      gate,
      gateParams,
    );
    // With every filter by rest, one UNION branch per
    // filter: the OR between branches scanned the table
    // probing each branch per row (10 kinds[7] + common #t
    // filters: 26.2 ms returning zero), while each branch
    // alone enters through its rest's index and UNION
    // deduplicates the ids between filters. With some dense
    // filter the usual OR remains: UNION would materialize
    // its ids.
    final countValue = branches == null
        ? _prepared.selectPrepared(
                'SELECT COUNT(*) AS c FROM '
                '${_countFrom(filters, queries, gate, (changes, version))} '
                'WHERE ($where) AND $gate AND $groupGate',
                [...whereParams, ...gateParams, ...groupGateParams],
              ).first['c']
              as int
        : _prepared.selectPrepared(
                'SELECT COUNT(*) AS c FROM (${[for (final branch in branches) 'SELECT id FROM events WHERE (${branch.$1}) '
                      'AND $gate AND $groupGate'].join(' UNION ')})',
                [
                  for (final branch in branches) ...[
                    ...branch.$2,
                    ...gateParams,
                    ...groupGateParams,
                  ],
                ],
              ).first['c']
              as int;
    _countsCache.save(k.key, (changes, version, countValue));
    return countValue;
  }

  /// Cap for the kind-rarity count in [_countFrom]: kinds
  /// matching more rows than this are common, and walking
  /// the authors instead is bounded by their own rows.
  static const _kindCountCap = 4097;

  /// The FROM clause for a count (and for [records]):
  /// plain `events`, except when every filter names
  /// several exact authors with kinds and nothing else
  /// (no ids, tags or search), where the planner walks
  /// the (kind, created_at) index probing the pubkey with
  /// a row lookup per candidate -- pubkey is not in that
  /// index -- while the pubkey index carries kind and
  /// expiration and answers covering, one range per
  /// author. REQ already forces that index for exact
  /// authors (sqlite_queries.dart) and cuts at the
  /// LIMIT; a count has no limit and records sort oldest
  /// first, so forcing it blindly would walk every row
  /// of prolific authors for a kind nobody writes, where
  /// the kind walk is empty. So the kinds' rarity is
  /// measured first, with a bounded count cached under
  /// the database generation like the tag rarity counts
  /// (driver_tag.dart): only common kinds (over
  /// [_kindCountCap] rows across the union of the
  /// filters' kinds, which is the walk the planner
  /// would pay) force the pubkey index, rare kinds keep
  /// the planner's kind walk. The accepted cost mirrors
  /// REQ's: authors whose rows are mostly other kinds
  /// are scanned past them, bounded by their own rows
  /// instead of the kind ranges. One author keeps the
  /// planner, which already enters through the pubkey
  /// index there, and a gate that admits nothing ('0',
  /// anonymous private kinds) needs no decision. Same
  /// rows either way; only the walk changes.
  ///
  /// Single-filter count, cold-varied in process,
  /// before/after AOT binaries alternated x3, sink
  /// identical (.tmp/bench_count_authors_full.dart):
  /// 100 sparse authors over 19,000 kind-1 events,
  /// kinds[1] ~10,674-10,988 -> ~1,253-1,438 us/query
  /// and kinds[1,6,7] ~11,226-11,596 -> ~1,534-1,750,
  /// 100 absent authors kinds[1] ~10,475-11,328 ->
  /// ~374-392, 100 prolific authors over 73,000 kinds[1]
  /// ~44,946-47,667 -> ~9,251-10,038 and kinds[1,6,7]
  /// ~44,926-47,679 -> ~10,524-11,827, 100 sparse
  /// authors in that database ~43,687-47,226 ->
  /// ~1,243-1,284; rare kinds[7], no-author kinds[1]
  /// and the REQ feed unchanged. The accepted corner,
  /// measured: 100 authors flooded with kind 7 counted
  /// for kinds[1] (9,000 from others) ~5,333-5,564 ->
  /// ~8,185-12,008 us, bounded by the authors' own rows.
  /// Records and multi-filter counts measured the same
  /// walk before this decision covered them
  /// (.tmp/bench_records.dart, 19,000 kind-1 + 1,000
  /// kind-7): records for 100 sparse authors kinds[1]
  /// ~13,091 -> ~11,412 us/query (the rest is returning
  /// and sorting 6,500 records), kinds[1,6,7] ~18,904
  /// -> ~10,519, absent authors ~5,531 -> ~358, rare
  /// kinds[7] ~1,141 unchanged (planner, kept); a
  /// two-filter count of 100 + 100 sparse authors
  /// kinds[1] ~16,607 -> ~2,952 and kinds[1] + kinds[7]
  /// ~9,785 -> ~2,672, against ~1,111 for the
  /// single-filter count already forced (before/after
  /// binaries alternated x3, sink identical).
  String _countFrom(
    List<Filter> filters,
    List<SqlQuery> queries,
    String gate,
    (int, int)? generation,
  ) {
    if (gate == '0') return 'events';
    final kinds = <int>{};
    for (var i = 0; i < filters.length; i++) {
      final filter = filters[i];
      final filterKinds = filter.kinds;
      if (filterKinds == null ||
          filterKinds.isEmpty ||
          (filter.authors?.length ?? 0) < 2 ||
          filter.tagFilters.isNotEmpty ||
          !queries[i].exactAuthors ||
          queries[i].terms.isNotEmpty) {
        return 'events';
      }
      kinds.addAll(filterKinds);
    }
    final kindList = kinds.toList();
    final kindRows = _prepared.boundedCount(
      'SELECT count(*) AS c FROM (SELECT 1 FROM events '
      'INDEXED BY idx_events_kind_created WHERE kind IN '
      '(${List.filled(kindList.length, '?').join(', ')}) '
      'LIMIT $_kindCountCap)',
      kindList,
      generation: generation,
    );
    return kindRows >= _kindCountCap
        ? 'events INDEXED BY idx_events_pubkey_created'
        : 'events';
  }

  /// The count cache's answer for [filters] when it
  /// holds one still valid under the database
  /// generation, else null: the reader-pool dispatch
  /// (session.dart) checks this first, so a repeat count
  /// is served here and only a miss -- the scan -- can
  /// move to a reader. The purge runs first exactly as
  /// in [count]: an expired batch deleted here moves
  /// total_changes, so a cached count that included
  /// just-expired events can never match afterwards.
  int? cachedCount(
    List<Filter> filters, {
    Set<String> authenticated = const {},
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
  }) {
    _purgeExpired(null, expiredPurgeBatch);
    if (filters.isEmpty) return 0;
    final k = _countKey(
      filters,
      authenticated: authenticated,
      hideGroups: hideGroups,
      hideGroupMetadata: hideGroupMetadata,
    );
    final (changes, version) = _prepared.generation();
    final cached = _countsCache[k.key];
    if (cached != null && cached.$1 == changes && cached.$2 == version) {
      return cached.$3;
    }
    return null;
  }

  // The cache key for a count, shared by [count] and
  // [cachedCount] so both name the same entry, plus the
  // translated query and gates when building the key
  // already produced them.
  //
  // The usual key is the already translated query (where
  // + params + gates) as one JSON string: two filters
  // that translate the same count the same, and the
  // hidden groups go explicitly because they travel
  // through the temporary table, not through params.
  // The hidden sets enter as memoized tokens, not a
  // fresh sort of every hidden id per count (see
  // gateSetToken in sqlite_gates.dart); a set of at most
  // one id stays inline, a shape no token can collide
  // with in the JSON encoding. The params carry the
  // current second (the NIP-40 expiration bound), so an
  // entry only ever answers within the second it was
  // computed in.
  //
  // A count naming many values -- a feed's 1,000 authors,
  // 1,000 ids -- breaks that string key the way it broke
  // the hot cache's (hot_cache_key.dart), only worse:
  // jsonEncode over the params built a 70 KB string
  // (~700 us) and hashing it for the map walked it again
  // (~200), so a repeated 1,000-author COUNT hit cost
  // ~1,011-1,021 us, a fifth of its ~4,970-5,119 us cold
  // scan, while a small count hit is ~10; keyed as an
  // object the hit is ~76-84 us and the cold count also
  // drops the encode, ~3,896-3,980 (500 authors hit
  // ~435-445 -> ~42-46, 1,000 ids ~1,002-1,021 -> ~73-75,
  // small unchanged; .tmp/bench_count_key.dart, 20,000
  // seeded events, before/after AOT binaries alternated
  // x3, sink identical). Those counts key by the
  // same BigHotKey object the hot cache uses -- canonical
  // filter/gate parts copied once, cheap hash, exact
  // element-by-element equality -- plus the current
  // second, keeping the expiration distinction the params
  // carried. Its distinctions are at least the string
  // key's (null against empty, order, kinds, bounds,
  // search, the authenticated set in full and the
  // hidden-group tokens; a filter's limit also
  // distinguishes, which only splits an entry a count
  // ignores), so no count can cross to a different
  // filter or gate set. The translation is skipped
  // entirely on this path and built only on a miss
  // (count), so a hit also saves filterToSql and the
  // gates; nothing is materialized for a hit that runs
  // no query.
  ({
    Object key,
    ({
      List<SqlQuery> queries,
      String gate,
      List<Object?> gateParams,
      String groupGate,
      List<Object?> groupGateParams,
    })?
    translation,
  })
  _countKey(
    List<Filter> filters, {
    required Set<String> authenticated,
    required Set<String> hideGroups,
    required Set<String> hideGroupMetadata,
  }) {
    if (_isBigCount(filters, authenticated)) {
      return (
        key: _BigCountKey(
          bigHotCacheKey(filters, authenticated, hideGroups, hideGroupMetadata),
          DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ),
        translation: null,
      );
    }
    final t = _translate(
      filters,
      authenticated: authenticated,
      hideGroups: hideGroups,
      hideGroupMetadata: hideGroupMetadata,
    );
    final (orWhere, params) = orWhereOfQueries(t.queries);
    Object hiddenKey(Set<String> xs) =>
        xs.length <= 1 ? xs.toList() : gateSetToken(xs);
    return (
      key: jsonEncode([
        orWhere,
        params,
        t.gate,
        t.gateParams,
        t.groupGate,
        hiddenKey(hideGroups),
        hiddenKey(hideGroupMetadata),
      ]),
      translation: t,
    );
  }

  /// Whether a count names enough values for the object
  /// key: over 32 across every filter's ids, authors,
  /// kinds and tag values plus the authenticated set, or
  /// a long search -- past that the JSON string and its
  /// hash cost more than copying and comparing parts.
  bool _isBigCount(List<Filter> filters, Set<String> authenticated) {
    var values = authenticated.length;
    if (values > 32) return true;
    for (final f in filters) {
      if ((f.search?.length ?? 0) > 2048) return true;
      values +=
          (f.ids?.length ?? 0) +
          (f.authors?.length ?? 0) +
          (f.kinds?.length ?? 0);
      for (final v in f.tagFilters.values) {
        values += v.length;
      }
      if (values > 32) return true;
    }
    return false;
  }

  /// The translated queries and gates for a count: what
  /// [count] runs on a miss, and what the small key is
  /// encoded from.
  ({
    List<SqlQuery> queries,
    String gate,
    List<Object?> gateParams,
    String groupGate,
    List<Object?> groupGateParams,
  })
  _translate(
    List<Filter> filters, {
    required Set<String> authenticated,
    required Set<String> hideGroups,
    required Set<String> hideGroupMetadata,
  }) {
    final queries = [for (final f in filters) filterToSql(f)];
    // The gate ANDs outside the OR of filters, so it can
    // narrow by the union of kinds only when every filter
    // names its kinds (sqlite_gates.dart, privateGate).
    final (gate, gateParams) = _gates.privateGate(
      authenticated,
      kinds: filters.every((f) => f.kinds != null)
          ? [for (final f in filters) ...f.kinds!]
          : null,
    );
    final (groupGate, groupGateParams) = _gates.groupsGate(
      hideGroups,
      hideGroupMetadata,
    );
    return (
      queries: queries,
      gate: gate,
      gateParams: gateParams,
      groupGate: groupGate,
      groupGateParams: groupGateParams,
    );
  }

  /// OR condition over several filters for [count] and the
  /// multi-filter `auth` hint: each filter uses its
  /// [_whereByRest] when that pays off, otherwise its usual
  /// where with the FTS prefilter. Before, [_whereByRest]
  /// only applied to a single filter and with 2..10 filters
  /// every branch materialized its tag ids.
  ///
  ///
  /// The third value holds the per-filter rest branches when
  /// EVERY filter goes by rest (to count by UNION, see
  /// [count]); null when any filter uses its usual where.
  (String, List<Object?>, List<(String, List<Object?>)>?) _whereForFilters(
    List<Filter> filters,
    List<SqlQuery> queries,
    String gate,
    List<Object?> gateParams,
  ) {
    final parts = <String>[];
    final params = <Object?>[];
    final branches = <(String, List<Object?>)>[];
    var allByRest = true;
    for (var i = 0; i < filters.length; i++) {
      final byRest = _whereByRest(filters[i], queries[i], gate, gateParams);
      if (byRest != null) {
        parts.add('(${byRest.$1})');
        params.addAll(byRest.$2);
        branches.add(byRest);
      } else if (queries[i].matchFts == null) {
        allByRest = false;
        parts.add('(${queries[i].where})');
        params.addAll(queries[i].params);
      } else {
        allByRest = false;
        parts.add(
          '(${queries[i].where} AND events.rowid IN '
          '(SELECT rowid FROM events_fts WHERE events_fts MATCH ?))',
        );
        params
          ..addAll(queries[i].params)
          ..add(queries[i].matchFts);
      }
    }
    return (parts.join(' OR '), params, allByRest ? branches : null);
  }

  /// Alternative condition for a filter with tag letters
  /// and a rest (kinds/authors/ids) rarer than the driving
  /// letter, or null when it does not pay off: `events`
  /// drives through the rest's index and each letter is
  /// probed by primary key with EXISTS, instead of the
  /// where's `id IN (SELECT ...)`, which materializes every
  /// tag id even when the result is empty. REQ already
  /// chose sides this way (driver_tag.dart,
  /// an external bench), but COUNT and records
  /// (NEG-OPEN) did not: with 60,000 kind 1 and #t topic in
  /// 30,000, COUNT kinds[7] + #t took 70.4 ms over
  /// WebSocket returning zero, authors with 30 events + #t
  /// 33.1-33.8 and #t [topic, other] + kinds[7] 143.7
  /// (varying `since` to dodge the count cache;
  /// an external bench). EXISTS and not JOIN:
  /// an event with two accepted values is not duplicated,
  /// so COUNT needs no DISTINCT and records no GROUP BY
  /// (the GROUP BY also scanned the whole primary key in
  /// records). With `search` it is not used: the FTS
  /// prefilter goes in the usual where. The dense case
  /// (rest also common) keeps the usual where, which
  /// already touches only matches.
  (String, List<Object?>)? _whereByRest(
    Filter filter,
    SqlQuery sqlQuery,
    String gate,
    List<Object?> gateParams,
  ) {
    if (sqlQuery.terms.isNotEmpty || sqlQuery.tagLetters.isEmpty) {
      return null;
    }
    final driver = drivingLetter(_prepared, sqlQuery.tagLetters);
    if (driver == null ||
        !restRarerThanTag(_prepared, filter, driver, gate, gateParams)) {
      return null;
    }
    final cond = [sqlQuery.whereWithoutTags];
    final params = [...sqlQuery.paramsWithoutTags];
    for (final letter in sqlQuery.tagLetters) {
      cond.add(
        'EXISTS (SELECT 1 FROM event_tags WHERE '
        'event_tags.event_id = events.id AND event_tags.name = ? '
        'AND event_tags.value IN '
        '(${List.filled(letter.$2.length, '?').join(', ')}))',
      );
      params.add(letter.$1);
      params.addAll(letter.$2);
    }
    return (cond.join(' AND '), params);
  }

  /// NIP-67 `auth` hint: whether any event matches [filters]
  /// but stayed hidden because the connection is not
  /// authenticated (legacy DM kind 4, gift wrap 1059, app data
  /// 78/30078, drafts, or a private NIP-29 group). It is an
  /// existence check with LIMIT 1, not a count, so an
  /// anonymous REQ can be told that authenticating might
  /// reveal more.
  bool hasAuthHidden(
    List<Filter> filters, {
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
  }) {
    if (filters.isEmpty) return false;
    final queries = [for (final f in filters) filterToSql(f)];
    final (orWhere, params) = orWhereOfQueries(queries);
    final (groupGate, groupGateParams) = _gates.groupsGate(
      hideGroups,
      hideGroupMetadata,
    );
    // Hidden = matches but is not served anonymously:
    // legacy DM kind 4 (NIP-04), gift wrap 1059, app data
    // 78/30078 (NIP-78), drafts 31234/1234/10013 (NIP-37) or
    // private-group message/metadata (NIP-29);
    // authenticating might reveal it, hence the hint.
    // Without hidden groups only the private kinds remain
    // and the kind condition goes first and alone, without
    // OR: with the OR the planner did not use the (kind,
    // created_at) index and probed the filter against every
    // candidate — with common search over 60,000 events
    // that was ~51 ms for this hint alone
    // (external bench), against ~0 with no private
    // events entering through the kind index.
    // A single filter with tag letters: JOIN against
    // event_tags instead of the where's
    // `id IN (SELECT ...)`, which materializes every tag id
    // before probing the first kind — a #t REQ with 30,000
    // matches and no kinds (the hint runs because it could
    // match a 1059) paid 160-324 ms in this existence check
    // alone, with the event query already resolved through
    // the tag index (external bench), with two
    // common values as much again
    // (external bench) and with two letters
    // (`#t + #p`) its own share
    // (external bench). The rarest letter drives
    // (driver_tag.dart) and the others are probed by
    // primary key. With the JOIN the planner drives from
    // the private kind probing the tag by primary key
    // (value IN with the values, one probe per value and
    // private event) or from the tag, whichever is smaller,
    // and cuts at LIMIT 1. The same value cap as the
    // sqlite_queries.dart branches: with hundreds of values
    // the probes per private event cost more than
    // materializing, and the usual where remains.
    final single = queries.length == 1 ? queries.single : null;
    final driver = single == null || single.tagLetters.isEmpty
        ? null
        : drivingLetter(_prepared, single.tagLetters);
    final byTag = driver != null;
    final others = driver == null
        ? null
        : probeOtherLetters(single!.tagLetters, driver);
    final from = !byTag
        ? 'events'
        : 'events JOIN event_tags ON event_tags.event_id = events.id'
              '${others!.joins}';
    // With several filters there is no driving letter
    // (above) and the OR where materialized each tag's ids,
    // just as in count: each filter with a rare rest probes
    // its letters by primary key (see _whereForFilters).
    // The rest estimate uses the anonymous gate: a
    // kinds[1059] + #t filter estimates zero servable and
    // enters through the kind index probing the tag, which
    // is the cheap thing here.
    final (whereMulti, multiParams, _) = queries.length > 1
        ? _whereForFilters(
            filters,
            queries,
            'kind NOT IN (4, 1059, 78, 30078, 31234, 1234, 10013)',
            const [],
          )
        : (orWhere, params, null);
    final where = !byTag
        ? '($whereMulti)'
        : '(${single!.whereWithoutTags} AND event_tags.name = ? '
              'AND event_tags.value IN '
              '(${List.filled(driver.$2.length, '?').join(', ')}) '
              'AND ${others!.where})';
    final whereParams = !byTag
        ? multiParams
        : [
            // The FROM parameters (other letters' JOIN) come
            // before the WHERE ones in the SQL text.
            ...others!.paramsJoins,
            ...single!.paramsWithoutTags,
            driver.$1,
            ...driver.$2,
            ...others.whereParams,
          ];
    if (hideGroups.isEmpty && hideGroupMetadata.isEmpty) {
      // CROSS JOIN: events first, so it enters through the
      // private-kind index and probes the tag by primary
      // key. Without fixing the order, the planner walked
      // the tag's 30,000 matches probing each event's kind,
      // even with no private event at all (110 ms of the #t
      // REQ in the bench, against 0.01 ms of SQL entering by
      // kind).
      // With exact authors the planner entered through the
      // pubkey index and probed the kind on EVERY event of
      // those authors before concluding there are no hidden
      // ones: the feed of 100 prolific accounts (600 events
      // each) paid ~173 ms of SQL for this hint alone
      // (46.8 ms the whole REQ over WebSocket,
      // an external bench), even with no
      // private event. INDEXED BY on the kind index leaves
      // it at 7 lookups (0.02 ms); if there are many private
      // ones, it walks them probing the filter, just as the
      // tag case already did with the CROSS JOIN. Without
      // authors nothing is forced: with ids the primary key
      // rules and with search the where's FTS.
      final kindIndex = single != null && single.exactAuthors
          ? ' INDEXED BY idx_events_kind_created'
          : '';
      final fromKind = !byTag
          ? 'events$kindIndex'
          : 'events$kindIndex CROSS JOIN event_tags '
                'ON event_tags.event_id = events.id${others!.joins}';
      return _prepared
          .selectPrepared(
            'SELECT 1 FROM $fromKind WHERE kind IN '
            '(4, 1059, 78, 30078, 31234, 1234, 10013) '
            'AND $where LIMIT 1',
            whereParams,
          )
          .isNotEmpty;
    }
    return _prepared.selectPrepared(
      'SELECT 1 FROM $from WHERE $where '
      'AND (kind IN (4, 1059, 78, 30078, 31234, 1234, 10013) '
      'OR NOT ($groupGate)) LIMIT 1',
      [...whereParams, ...groupGateParams],
    ).isNotEmpty;
  }

  /// Total number of stored events, not counting expired
  /// ones (NIP-40): the count filters expiration in SQL and
  /// one purge batch runs, instead of purging everything
  /// before counting (limits.dart, expiredPurgeBatch).
  int get totalCount {
    _purgeExpired(null, expiredPurgeBatch);
    // Unary `+` as in sql_query.dart: same count, but the
    // scan stays on the covering expiration index instead
    // of the MULTI-INDEX OR (~865 -> ~495 us over 13,000
    // events, an external bench).
    return _prepared.selectPrepared(
          'SELECT COUNT(*) AS c FROM events WHERE +expiration IS NULL '
          'OR expiration >= ?',
          [DateTime.now().millisecondsSinceEpoch ~/ 1000],
        ).first['c']
        as int;
  }

  /// The (created_at, id) records matching [filter], oldest
  /// first, for NIP-77 negentropy. [limit] bounds the query:
  /// the handler asks for cap + 1 and rejects when the extra
  /// row arrives, without loading the whole set first. The
  /// same privacy gates as [count] apply.
  List<(int, String)> records(
    Filter filter, {
    required int limit,
    Set<String> authenticated = const {},
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
  }) {
    _purgeExpired(null, expiredPurgeBatch);
    final sqlQuery = filterToSql(filter);
    final (where, whereParams) = orWhereOfQueries([sqlQuery]);
    final (gate, params) = _gates.privateGate(
      authenticated,
      kinds: filter.kinds,
    );
    final (groupGate, groupGateParams) = _gates.groupsGate(
      hideGroups,
      hideGroupMetadata,
    );
    final byRest = _whereByRest(filter, sqlQuery, gate, params);
    final from = byRest == null
        ? _countFrom([filter], [sqlQuery], gate, null)
        : 'events';
    final base =
        'SELECT created_at, id FROM $from '
        'WHERE (${byRest?.$1 ?? where}) AND $gate AND $groupGate';
    final baseParams = [
      ...(byRest?.$2 ?? whereParams),
      ...params,
      ...groupGateParams,
    ];
    // A large limit is the negentropy sync that fits under
    // the cap: the matching set is returned whole, so fetch
    // it unordered and sort in Dart instead of paying
    // SQLite's sorter over rows the index walk already
    // visited (the walk is by author or kind, never in
    // created_at order across the whole set). Fetching
    // limit + 1 proves the set fits: at most limit rows
    // back means nothing was cut and the Dart sort is the
    // exact oldest-first order; one row more means the
    // oldest limit are needed, which only the ordered
    // query can pick, so it redoes the reply and the
    // unordered rows are discarded. The unordered fetch
    // itself is one group_concat row -- ids joined with no
    // separator (a stored id is 64 hex chars, enforced by
    // event validation before save; a fetched set whose
    // ids do not slice into 64-char pieces matching the
    // date count falls back to stepping rows) and dates
    // comma-joined -- instead of stepping limit + 1
    // rows across the FFI into Dart tuples: stepping was
    // ~0.6 us a row whether the rows were kept or
    // discarded over the cap, which made the over-cap
    // redo pay the discarded fetch at full price on top
    // of the ordered query, while the concat is built
    // inside the engine and only the surviving set is
    // split and parsed in Dart. A size probe first
    // (LIMIT 1 OFFSET limit, same FROM/WHERE/gates) was
    // measured too: it took the over-cap shapes a little
    // further but taxed every under-cap sync a second
    // walk of the set (~+15% sparse authors, ~+40% rare
    // kinds), so the concat, which cheapens both sides,
    // is the one kept. Small limits keep the ordered
    // query alone: the cut is the point there and the
    // discarded fetch would be pure overhead
    // (.tmp/bench_records2.dart, 19,000 kind-1 + 1,000
    // kind-7 events, AOT binaries alternated, sink
    // identical: records for 100 sparse authors kinds[1]
    // ~11,146-11,290 -> ~6,327-6,593 us/query at limit
    // 10,001 and ~9,350-9,662 -> ~6,185-6,198 at limit
    // 50,001, kinds[1,6,7] ~10,273-11,367 ->
    // ~6,888-7,504, no authors kinds[1] whole set
    // ~17,614-18,331 -> ~16,255-16,370; the concat then
    // took the over-cap corner that fetch left and
    // cheapened the under-cap fetch too
    // (.tmp/bench_records3.dart, same seed, binaries
    // alternated x3, sink identical, medians: no authors
    // kinds[1] limit 10,001 over 19,000 matching
    // ~14,978-15,562 -> ~13,683-15,049, just over the cap
    // ~14,698-15,194 -> ~11,083-11,862, 100 sparse
    // authors limit 6,001 over 6,500 matching
    // ~13,268-13,373 -> ~10,775-11,475; under the cap,
    // 100 sparse authors limit 10,001 ~6,245-6,373 ->
    // ~4,642-5,334, no authors kinds[1] limit 50,001
    // whole set ~15,869-16,007 -> ~11,465-12,572, rare
    // kinds[7] ~1,198-1,250 -> ~997-1,031; absent
    // authors pay the concat setup, ~338-346 ->
    // ~347-365; small-limit cut, count and latest_100
    // controls unchanged).
    if (limit > 512) {
      final row = _prepared.selectPrepared(
        "SELECT group_concat(id, ''), group_concat(created_at, ',') "
        'FROM ($base LIMIT ?)',
        [...baseParams, limit + 1],
      ).first;
      final ids = row.columnAt(0) as String?;
      if (ids == null) return const [];
      final count = ids.length ~/ 64;
      if (ids.length == count * 64) {
        // Over the cap (count > limit) falls through to
        // the ordered query, which picks the oldest limit.
        if (count <= limit) {
          // Scan the dates once and sort by index (or not
          // at all when the walk came back monotonic, the
          // usual newest-first case) instead of splitting
          // and int.parse-ing one string per date and
          // sorting tuples (records_concat.dart). A set
          // whose dates do not scan as plain non-negative
          // integers falls through to the ordered query.
          final records = recordsFromConcat(
            ids,
            row.columnAt(1) as String,
            count,
          );
          if (records != null) return records;
        }
      } else {
        // Ids that are not 64 chars cannot be sliced out of
        // the concat; step the rows instead, as before.
        final statement = _prepared.statementFor('$base LIMIT ?');
        final records = <(int, String)>[];
        try {
          final cursor = statement.selectCursor([...baseParams, limit + 1]);
          while (cursor.moveNext()) {
            final r = cursor.current;
            records.add((r.columnAt(0) as int, r.columnAt(1) as String));
          }
        } finally {
          statement.reset();
        }
        if (records.length <= limit) {
          records.sort((a, b) {
            final byDate = a.$1.compareTo(b.$1);
            return byDate != 0 ? byDate : a.$2.compareTo(b.$2);
          });
          return records;
        }
      }
    }
    return [
      for (final f in _prepared.selectPrepared(
        '$base ORDER BY created_at ASC, id ASC LIMIT ?',
        [...baseParams, limit],
      ))
        (f.columnAt(0) as int, f.columnAt(1) as String),
    ];
  }
}

/// A big-list count-cache key: the hot cache's
/// [BigHotKey] over the filters and gates, plus the
/// second the count is computed in -- the distinction
/// the translated params carried through the NIP-40
/// expiration bound, so an entry never answers in a
/// later second when an event may have expired without
/// a write moving the generation.
class _BigCountKey {
  _BigCountKey(this._inner, this._second);

  final BigHotKey _inner;
  final int _second;

  /// Estimated retained bytes of the parts, for the
  /// cache byte budget (cache_lru.dart).
  int get approxBytes => _inner.approxBytes + 32;

  @override
  int get hashCode => Object.hash(_inner.hashCode, _second);

  @override
  bool operator ==(Object other) =>
      other is _BigCountKey &&
      other._second == _second &&
      other._inner == _inner;
}
