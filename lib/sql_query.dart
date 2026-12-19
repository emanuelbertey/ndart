/// Translation of a NIP-01 [Filter] into a SQLite WHERE clause, so
/// the engine does the filtering with indexes instead of Dart
/// scanning everything. Semantics identical to [Filter.coincide]:
/// prefixes on ids/authors, kinds, inclusive since/until, and
/// `#x` tags through the `event_tags` table.
library;

import 'search.dart';
import 'filter.dart';

/// Cap on the values of one tag letter for resolving it by
/// branches (one per value, sqlite_queries.dart) or probing
/// it by primary key on the auth path (sqlite_counts.dart):
/// each branch repeats the rest of the query and its
/// parameters, so with hundreds of values the SQL and the
/// parameters grow per value and the usual `IN` path wins
/// again (rare values in bulk already entered through the
/// index there; the expensive part was materializing common
/// values, and following 128 hashtags or mentions is already
/// a wide filter).
const maxTagBranchValues = 128;

/// Cap on kinds for resolving them by branches (one per kind,
/// sqlite_queries.dart), same criterion as
/// [maxTagBranchValues]: each branch repeats the rest of the
/// query and its parameters.
const maxKindBranches = 128;

/// A [Filter] translated to SQL: the main WHERE condition plus
/// the variants the query paths need (without search, without
/// tags, without kinds), each with its own parameters.
class SqlQuery {
  /// Creates the translation; see the fields for what each
  /// variant is for. [where] and [params] are the full filter.
  SqlQuery(this.where, this.params,
      {this.relevance,
      this.relevanceParams = const [],
      this.matchFts,
      this.terms = const [],
      this.whereWithoutSearch = '1',
      this.paramsWithoutSearch = const [],
      this.tagLetters = const [],
      this.whereWithoutTags = '1',
      this.paramsWithoutTags = const [],
      this.kindBranches = const [],
      this.whereWithoutKinds = '1',
      this.paramsWithoutKinds = const [],
      this.exactAuthors = false});

  /// Condition without the WHERE keyword; `0` if nothing can
  /// match.
  final String where;

  /// Parameters for [where], in placeholder order.
  final List<Object?> params;

  /// NIP-50: the already parsed `search` terms and the
  /// condition without the content LIKEs, for the recent
  /// window in sqlite_store.dart: fetch the latest events
  /// matching the rest of the filter and test the terms in
  /// Dart over that bounded window, instead of ranking every
  /// match in the database.
  final List<String> terms;

  /// Condition like [where] but without the search LIKEs.
  final String whereWithoutSearch;

  /// Parameters for [whereWithoutSearch], in placeholder order.
  final List<Object?> paramsWithoutSearch;

  /// NIP-50: relevance expression (term occurrences) for
  /// ordering search results, not by date. Null without
  /// `search`: a constant term in the ORDER BY kept SQLite
  /// from using the (kind, created_at) index to sort, so it
  /// sorted every matching row before the LIMIT. Only used
  /// when there is no [matchFts] (short terms): with the FTS
  /// index, `bm25(events_fts)` ranks instead, scoring without
  /// building a content copy per row like the `replace` here.
  final String? relevance;

  /// Parameters for [relevance]: the search terms.
  final List<Object?> relevanceParams;

  /// NIP-50: MATCH expression for the trigram FTS5 index, for
  /// terms of 3 or more characters, or null if there are
  /// none. It travels apart from [where] because each query
  /// uses it differently: the query JOINs events_fts to
  /// order by bm25 and the rest (COUNT, records, hidden) use
  /// it as a `rowid IN (SELECT ... MATCH ?)` prefilter. The
  /// LIKE in [where] verifies exactly over the candidates,
  /// so the semantics stay the usual ones (literal substring,
  /// accents and punctuation included; the trigram index
  /// excludes no LIKE match). A 1-2 character term has no
  /// trigrams: only the LIKE remains, as before.
  final String? matchFts;

  /// Tag letters of the filter (`#t: [topic, other]`,
  /// `#p: [...]`), when it carries at least one and none is
  /// empty (an empty one matches nothing and [where] already
  /// says so with `0`), plus the condition without any of
  /// them. The date-ordered query (sqlite_queries.dart)
  /// drives from the (name, value, created_at DESC, event_id)
  /// index of event_tags: one driving letter (the only one,
  /// or the rarest per driver_tag.dart), one JOIN per
  /// value, each branch walking its already sorted range and
  /// stopping at the LIMIT, several values joined with UNION
  /// ALL and deduplicated by id outside; the other letters
  /// are probed by primary key with EXISTS. The
  /// `id IN (SELECT ...)` condition in [where] materialized
  /// every id of the tag and sorted before the LIMIT. COUNT
  /// and records keep the usual [where] (an exact count does
  /// have to touch every match; it has a cache).
  final List<(String, List<String>)> tagLetters;

  /// Condition like [where] but without any tag letter.
  final String whereWithoutTags;

  /// Parameters for [whereWithoutTags], in placeholder order.
  final List<Object?> paramsWithoutTags;

  /// Kinds of the filter when it carries 2 to [maxKindBranches]
  /// of them (with just one, `kind IN (?)` already enters
  /// through the index and stops at the LIMIT), plus the
  /// condition without the kinds one. The date-ordered query
  /// (sqlite_queries.dart) runs one branch per kind walking
  /// (kind, created_at DESC, id) and stopping at the LIMIT,
  /// joined with UNION ALL: with `kind IN (?, ?)` the planner
  /// scanned the created_at index testing the kind row by
  /// row. COUNT and records keep the usual [where].
  final List<int> kindBranches;

  /// Condition like [where] but without the kinds condition.
  final String whereWithoutKinds;

  /// Parameters for [whereWithoutKinds], in placeholder order.
  final List<Object?> paramsWithoutKinds;

  /// The filter carries exact authors (hex64) and no ids: the
  /// date-ordered query may force the (pubkey, created_at
  /// DESC, id) index with INDEXED BY (sqlite_queries.dart)
  /// and the `auth` path the kind one (sqlite_counts.dart),
  /// because with many authors the planner chooses badly in
  /// both (see those files). A short internal prefix is not
  /// index equality and with ids the primary key rules, so
  /// nothing is forced there.
  final bool exactAuthors;
}

/// The [prefix, successor) range equivalent to startsWith,
/// usable through an index. Null when the empty prefix
/// matches everything.
(String, String)? _prefixRange(String prefix) {
  if (prefix.isEmpty) return null;
  final units = prefix.codeUnits.toList();
  while (units.isNotEmpty && units.last == 0xFFFF) {
    units.removeLast();
  }
  if (units.isEmpty) return (prefix, '\u{10FFFF}');
  units[units.length - 1]++;
  return (prefix, String.fromCharCodes(units));
}

/// ids/authors to SQL. A 64-character value can only match
/// by equality (the column is hex64), so it goes through
/// `IN` over the primary key/index; only short prefixes
/// (< 64, internal use: REQ requires exact hex64,
/// limits.dart) go by range, and one longer than 64 never
/// matches and is dropped. Everything used to go by OR
/// ranges: with 20,000 seeded events a REQ with 1,000
/// distinct ids took a 1,150 ms median over WebSocket
/// (SQLite does not merge 1,000 OR ranges with the ORDER BY
/// and scans), against 0.93 ms with a single id; through
/// `IN` the same REQ drops to 11.98 ms, almost all of it
/// parsing/validating the message
/// (banco/bench_filtro_duplicados.py).
/// Adds the ids/authors condition to [cond]/[params] and
/// returns whether [values] is non-empty and all exact
/// hex64 (the `exactAuthors` signal of [SqlQuery]).
bool _prefixes(List<String> cond, List<Object?> params, String column,
    List<String> values) {
  if (values.isEmpty) {
    cond.add('0');
    return false;
  }
  // The common case (REQ requires exact hex64, limits.dart)
  // is one scan and a single IN, without building the exact
  // sublist and the parts list the mixed case below needs.
  var allExact = true;
  for (final v in values) {
    if (v.isEmpty) return false; // empty prefix: matches everything
    if (v.length != 64) allExact = false;
  }
  if (allExact) {
    cond.add('($column IN (${_placeholders(values.length)}))');
    params.addAll(values);
    return true;
  }
  final exact = [
    for (final v in values)
      if (v.length == 64) v,
  ];
  final parts = <String>[];
  if (exact.isNotEmpty) {
    parts.add('$column IN (${_placeholders(exact.length)})');
    params.addAll(exact);
  }
  for (final p in values) {
    if (p.length >= 64) continue;
    final range = _prefixRange(p)!;
    parts.add('($column >= ? AND $column < ?)');
    params.addAll([range.$1, range.$2]);
  }
  cond.add(parts.isEmpty ? '0' : '(${parts.join(' OR ')})');
  return false;
}

// The placeholder string depends only on the count, and
// building it with List.filled(n, '?').join(', ') cost
// ~6.5 µs at n=100 (a 100-author REQ paid it per query)
// against ~0.02 µs cached. Counts past the cap are built
// by repetition and not retained, so the cache stays
// bounded by the cap itself.
final _placeholderCache = <int, String>{};

String _placeholders(int n) {
  if (n == 1) return '?';
  final cached = _placeholderCache[n];
  if (cached != null) return cached;
  final built = '${'?, ' * (n - 1)}?';
  if (n <= 2048) _placeholderCache[n] = built;
  return built;
}

/// Translates filter [f] into a [SqlQuery]: the full WHERE
/// condition and the search/tag/kind variants described on
/// the fields. Values always travel as parameters, never
/// interpolated into the SQL text.
///
/// Every variant carries the NIP-40 expiration condition
/// (`expiration IS NULL OR expiration >= now`): expired
/// events are filtered in SQL instead of relying on the purge
/// having deleted them first, because the purge now runs in
/// bounded batches per query (limits.dart,
/// expiredPurgeBatch) and an expired event may still be in
/// the table waiting for its batch. It goes first so the
/// snapshots below (without kinds, without tags, without
/// search) all inherit it with its parameter in place. The
/// composite indexes carry `expiration` as last column
/// (sqlite_schema.dart) so id/count walks stay covering:
/// without it a kind count over 60,000 events went from
/// 4.4 ms to 34.6 ms of row lookups
/// (banco/sonda_expiracion_where.dart).
SqlQuery filterToSql(Filter f, {int? nowSeconds}) {
  final now = nowSeconds ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  // NIP-40: expired events are not served, purged or not
  // (see above). `events.expiration` is qualified: the tag
  // query JOINs event_tags and the bare name would be
  // ambiguous if that table gained a same-named column.
  // The unary `+` is a no-op on the value but keeps that
  // term from being indexable, so SQLite cannot pick the
  // MULTI-INDEX OR over idx_events_expiration: with a
  // small LIMIT on a broad filter (no kinds/authors/tags)
  // it materialized every row and sorted with a temp
  // B-tree instead of walking idx_events_created and
  // stopping at the limit — latest_1 over 13,000 events
  // cost ~5,990 us in process against ~20 with the `+`,
  // same rows either way (.tmp/bench_marcas.dart,
  // .tmp/diag_or.dart; kind/author/tag/count shapes were
  // unchanged within noise).
  final cond = <String>[
    '(+events.expiration IS NULL OR events.expiration >= ?)'
  ];
  final params = <Object?>[now];
  if (f.ids != null) _prefixes(cond, params, 'id', f.ids!);
  final exactAuthors =
      f.authors != null && _prefixes(cond, params, 'pubkey', f.authors!);
  // Snapshot before kinds: the condition without them, for
  // the branch query (see kindBranches). What follows
  // (since/until, tags, search) is added to both.
  final condWithoutKinds = List<String>.of(cond);
  final paramsWithoutKinds = List<Object?>.of(params);
  if (f.kinds != null) {
    if (f.kinds!.isEmpty) {
      cond.add('0');
    } else {
      cond.add('kind IN (${_placeholders(f.kinds!.length)})');
      params.addAll(f.kinds!);
    }
  }
  // events.created_at qualified: the tag-index-driven query
  // JOINs event_tags, which also has created_at, and the
  // bare name would be ambiguous.
  if (f.since != null) {
    cond.add('events.created_at >= ?');
    params.add(f.since);
    condWithoutKinds.add('events.created_at >= ?');
    paramsWithoutKinds.add(f.since);
  }
  if (f.until != null) {
    cond.add('events.created_at <= ?');
    params.add(f.until);
    condWithoutKinds.add('events.created_at <= ?');
    paramsWithoutKinds.add(f.until);
  }
  // Snapshot before the tags: the condition without any
  // letter, for the query driving from event_tags (see
  // tagLetters). The search LIKEs are added to both later.
  final condWithoutTags = List<String>.of(cond);
  final paramsWithoutTags = List<Object?>.of(params);
  final tagLetters =
      f.tagFilters.isNotEmpty && f.tagFilters.values.every((v) => v.isNotEmpty)
          ? [
              for (final e in f.tagFilters.entries) (e.key, e.value),
            ]
          : const <(String, List<String>)>[];
  for (final tag in f.tagFilters.entries) {
    if (tag.value.isEmpty) {
      cond.add('0');
      condWithoutKinds.add('0');
      continue;
    }
    // IN over the (name, value, event_id) index: SQLite
    // enters through the matching tags instead of scanning
    // events probing EXISTS.
    final tagCondition = 'id IN (SELECT event_id FROM event_tags WHERE '
        'name = ? AND value IN (${_placeholders(tag.value.length)}))';
    cond.add(tagCondition);
    params.add(tag.key);
    params.addAll(tag.value);
    condWithoutKinds.add(tagCondition);
    paramsWithoutKinds.add(tag.key);
    paramsWithoutKinds.addAll(tag.value);
  }
  // NIP-50: every term must be in the content (AND).
  // Without `lower(content)`: SQLite LIKE is already
  // ASCII case-insensitive (the term arrives lowercased
  // from searchTerms) and lower() also only lowers ASCII,
  // so the result is the same without allocating a copy of
  // the content per scanned row. `events.content` is
  // qualified: with the JOIN to events_fts (which also has
  // content) the bare name would be ambiguous.
  // The filter already parsed its terms at construction;
  // re-running searchTerms(f.search) here cost ~2 µs for a
  // 3-term search on every query. Copy so the query does
  // not alias the filter's list.
  final terms = f.terms.isEmpty ? const <String>[] : List<String>.of(f.terms);
  // Snapshot before adding the LIKEs: the recent window
  // tests the terms in Dart over this condition alone.
  // Every variant starts with the expiration condition, so
  // none is empty and the LIKEs append as a repeated
  // suffix instead of three more list joins of the same
  // prefix; the resulting strings are identical.
  final whereWithoutSearch = cond.join(' AND ');
  // Without tag letters (or without kinds) the variant
  // holds the same conditions as the full one at this
  // point, so its string is the same object, not a re-join.
  final baseWithoutTags =
      f.tagFilters.isEmpty ? whereWithoutSearch : condWithoutTags.join(' AND ');
  final baseWithoutKinds =
      f.kinds == null ? whereWithoutSearch : condWithoutKinds.join(' AND ');
  final paramsWithoutSearch = List<Object?>.of(params);
  String? matchFts;
  if (terms.isNotEmpty) {
    final fts = StringBuffer();
    for (final t in terms) {
      final pattern = likePattern(t);
      params.add(pattern);
      paramsWithoutTags.add(pattern);
      paramsWithoutKinds.add(pattern);
      if (t.runes.length >= 3) {
        if (fts.isNotEmpty) fts.write(' AND ');
        fts.write('"');
        fts.write(t.contains('"') ? t.replaceAll('"', '""') : t);
        fts.write('"');
      }
    }
    if (fts.isNotEmpty) matchFts = fts.toString();
  }
  // No terms, no suffix: concatenating '' would still copy
  // each variant string.
  final likeSuffix = " AND events.content LIKE ? ESCAPE '\\'" * terms.length;
  const relevanceTerm = '(length(events.content) - '
      'length(replace(lower(events.content), ?, \'\')))';
  final relevance = terms.isEmpty
      ? null
      : relevanceTerm + ' + $relevanceTerm' * (terms.length - 1);
  return SqlQuery(
      terms.isEmpty ? whereWithoutSearch : whereWithoutSearch + likeSuffix,
      params,
      relevance: relevance,
      relevanceParams: terms,
      terms: terms,
      whereWithoutSearch: whereWithoutSearch,
      paramsWithoutSearch: paramsWithoutSearch,
      tagLetters: tagLetters,
      whereWithoutTags:
          terms.isEmpty ? baseWithoutTags : baseWithoutTags + likeSuffix,
      paramsWithoutTags: paramsWithoutTags,
      kindBranches: f.kinds != null &&
              f.kinds!.length >= 2 &&
              f.kinds!.length <= maxKindBranches
          ? f.kinds!
          : const [],
      whereWithoutKinds:
          terms.isEmpty ? baseWithoutKinds : baseWithoutKinds + likeSuffix,
      paramsWithoutKinds: paramsWithoutKinds,
      exactAuthors: f.ids == null && exactAuthors,
      matchFts: matchFts);
}
