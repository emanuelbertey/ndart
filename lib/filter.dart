/// NIP-01 REQ filter plus NIP-12: any `#<one letter>` key
/// (upper case allowed) filters by the second element of
/// that letter's tag, OR between values and AND between
/// letters. [Filter.matches] is for live broadcast of a
/// single event; the stored query goes to SQL
/// (sql_query.dart) over `event_tags`.
///
/// The filter is parsed once at construction: broadcast
/// tests it against every incoming event, and before, each
/// getter reallocated its lists/map (and `matches`
/// lowercased the content even without a `search`).
/// Measured with an external bench (50 clients x
/// 20 subscriptions): ~1.1 ms/event just testing filters;
/// parsing once, ~0.11 ms/event with the same deliveries.
///
/// Values are indexed in sets at construction: a filter
/// can carry 1,000 values (limits.dart) and a connection
/// keep 200 live filters, so scanning the list per event
/// made 10 abusive connections charge tens of ms to every
/// honest event on the main thread
/// (external bench: authors x1,000
/// 31-60 ms/event, #p x1,000 ~6 ms/event, search over
/// 32 KiB 116-144 ms/event re-lowercasing per filter).
/// With sets and, per event, the lowercased content, the
/// result per search term and the tags by letter cached
/// (weak key), the four scenarios drop to <0.21 ms/event
/// and the per-filter cost is O(1) in values.
///
/// And they are deduplicated at construction (first
/// appearance order): filter semantics are set semantics,
/// but the SQL translation (sql_query.dart) charged
/// per copy — 1,000 copies of the same id were 1,000 OR
/// ranges and 2.3 s of main thread per REQ with 20,000
/// seeded events, against 0.93 ms with a single id
/// (external bench). Deduplicating here
/// fixes SQL, broadcast and the kind checks at once.
///
/// Live `search` has its own per-event index
/// ([_SearchIndex]): the per-term cache covers the same
/// term repeated, but 200 filters with DISTINCT terms (one
/// connection: 20 subs x 10 filters) re-scanned the whole
/// content per term — measured with
/// an external bench, an honest 32 KiB
/// event paid 34 ms of main thread for that single
/// connection (10 connections: 387 ms; 90 KiB: 95/968 ms),
/// and the attacker pays only the initial REQ. From the
/// third distinct term on, a bitset of the content's
/// uni/bi/trigrams is built and each new term is discarded
/// in O(term length) if some n-gram is absent; if it may
/// be present, `contains` confirms it, so the semantics
/// are exact (no false negatives: if the term occurs, all
/// its n-grams occur).
///
/// And between filters of one REQ/COUNT they are also
/// deduplicated ([Filter.withoutDuplicates]): the cap is
/// 10 filters, but nothing stopped them being 10 copies of
/// the same one, and each copy paid its SELECT with its
/// limit (sqlite_queries.dart), an OR of 10 identical
/// conditions in the exact COUNT and one retained copy per
/// subscription for broadcast. Measured with
/// an external bench (20,000 kind 1, Python
/// user over WS): COUNT kinds[1] x10 copies 32-49 ms
/// against 1.4-2.2 ms with one, and REQ short search
/// limit=1 x10 copies 4.7-5.8 ms against 1.7-2.9 ms,
/// returning the same; deduplicating, x10 copies costs the
/// same as one (COUNT 0.4-0.5 ms — same cache key as the
/// single filter — and search 1.4-1.6 ms). The comparison
/// is by sets (value order does not change what matches)
/// and pairwise: at most 10 filters, and distinct ones cut
/// off at the first differing field.
///
/// And the raw map is not retained: once parsed, [Filter]
/// keeps only the fields it uses. Before it also kept the
/// whole `raw`, so the padding of an unknown key (NIP-01
/// says to ignore it) and the already deduplicated copies
/// stayed alive as long as the subscription lived —
/// measured with an external bench: 30
/// connections x 20 subs x 10 filters with 12 KB of unknown
/// key (72 MB that filter nothing) raised RSS from 282 to
/// 376 MB (+94 MB); without retaining the raw map, +4 MB:
/// the padding dies with the message.
///
/// The parse itself is a single pass per field: the
/// deduplicated list and its index (exact set, prefixes,
/// kinds/tag sets) are built together instead of
/// `map(...).toSet().toList()` per field plus a second
/// pass to index it, `#t` lowercases while deduplicating
/// instead of deduplicating twice, and string values skip
/// the dynamic `toString()` dispatch. Same fields, same
/// order, same errors on malformed values; measured AOT
/// against the previous constructor, a `kinds`+`limit`
/// filter drops ~0.62 to ~0.38 µs, `authors`+`kinds`
/// ~1.15 to ~0.52 µs, a `#t` filter ~1.48 to ~0.69 µs
/// and 100 authors ~15.8 to ~7.4 µs.
library;

import 'dart:typed_data';

import 'search.dart';
import 'event.dart';

/// The fields and indexes [Filter._parse] builds in one
/// pass, handed to the private constructor.
typedef _ParsedFilter = ({
  List<String>? ids,
  List<String>? authors,
  List<int>? kinds,
  int? since,
  int? until,
  int? limit,
  String? search,
  List<String> terms,
  Map<String, List<String>> tagFilters,
  Set<String>? exactIds,
  List<String> prefixIds,
  Set<String>? exactAuthors,
  List<String> prefixAuthors,
  Set<int>? kindsSet,
  Map<String, Set<String>> tagsSet,
});

/// A parsed subscription filter: ids, authors, kinds, a time
/// window, a limit, an optional NIP-50 `search` and NIP-12
/// `#x` tag values. Every field is optional; an absent field
/// matches everything, while a present but empty list matches
/// nothing.
class Filter {
  /// Parses [raw] once and does not retain it (see above).
  /// Unknown keys are ignored, as NIP-01 requires, and
  /// duplicate values are dropped keeping first appearance.
  Filter(Map<String, dynamic> raw) : this._(_parse(raw));

  Filter._(_ParsedFilter p)
    : ids = p.ids,
      authors = p.authors,
      kinds = p.kinds,
      since = p.since,
      until = p.until,
      limit = p.limit,
      search = p.search,
      terms = p.terms,
      tagFilters = p.tagFilters,
      _exactIds = p.exactIds,
      _prefixIds = p.prefixIds,
      _exactAuthors = p.exactAuthors,
      _prefixAuthors = p.prefixAuthors,
      _kindsSet = p.kindsSet,
      _tagsSet = p.tagsSet;

  /// Accepted event ids (full hex64 or a shorter prefix).
  final List<String>? ids;

  /// Accepted author pubkeys (full hex64 or a shorter prefix).
  final List<String>? authors;

  /// Accepted event kinds.
  final List<int>? kinds;

  /// Oldest accepted `created_at`, inclusive (unix seconds).
  final int? since;

  /// Newest accepted `created_at`, inclusive (unix seconds).
  final int? until;

  /// Maximum number of stored events to return, if any.
  final int? limit;

  /// The raw NIP-50 `search` string, if present.
  final String? search;

  /// The parsed NIP-50 search terms (empty when there is no
  /// usable `search`); every term must occur in the content.
  final List<String> terms;

  /// NIP-12 tag filters: letter to accepted values.
  final Map<String, List<String>> tagFilters;

  // Indexes for matches: exact hex64 goes to an O(1) set;
  // only short prefixes (< 64) are scanned, and a value
  // longer than 64 can never prefix a 64-char id/pubkey.
  final Set<String>? _exactIds;
  final List<String> _prefixIds;
  final Set<String>? _exactAuthors;
  final List<String> _prefixAuthors;
  final Set<int>? _kindsSet;
  final Map<String, Set<String>> _tagsSet;

  /// The 64-character [ids] values as the set built at
  /// parse time, or null when [ids] is absent. Shared
  /// with the parse index: never mutate it. A query path
  /// that already proved every id hex64 (the picked ids
  /// in sqlite_queries.dart) reads the deduplicated ids
  /// from here instead of building the same set again
  /// (~59 us at 1,000 ids, .tmp/diag_walk3.dart).
  Set<String>? get exactIds => _exactIds;

  /// The 64-character [authors] values as the set built
  /// at parse time, or null when [authors] is absent.
  /// Shared with the parse index: never mutate it. The
  /// author date walk (sqlite_queries.dart), which only
  /// runs when every author is hex64, tests membership
  /// against this set instead of rebuilding it per query
  /// (~59 us at 1,000 authors, same bench).
  Set<String>? get exactAuthors => _exactAuthors;

  /// The [kinds] as the set built at parse time, or null
  /// when [kinds] is absent. Shared with the parse
  /// index: never mutate it.
  Set<int>? get kindsSet => _kindsSet;

  // The same tag sets as a list of (letter, values),
  // built lazily on the first `matches` that reaches the
  // tags: walking this list per event cost ~25% less
  // than iterating the map's entries (measured AOT, 100
  // filters on one event), but building it at parse time
  // charged ~0.8 µs to every tag filter parsed, most of
  // which only ever run a stored query.
  List<(String, Set<String>)>? _tagList;

  // Single-pass parse (see the library doc): each field's
  // deduplicated list and its index are built together.
  // Fields are read in the same order as before, so a
  // malformed filter throws on the same field first.
  static _ParsedFilter _parse(Map<String, dynamic> raw) {
    final (ids, exactIds, prefixIds) = _hexList(raw['ids']);
    final (authors, exactAuthors, prefixAuthors) = _hexList(raw['authors']);
    List<int>? kinds;
    Set<int>? kindsSet;
    final rawKinds = raw['kinds'];
    if (rawKinds != null) {
      kinds = <int>[];
      kindsSet = <int>{};
      final list = rawKinds as List;
      for (var i = 0; i < list.length; i++) {
        final k = list[i];
        final kind = k is int ? k : (k as num).toInt();
        if (kindsSet.add(kind)) kinds.add(kind);
      }
    }
    final since = _asInt(raw['since']);
    final until = _asInt(raw['until']);
    final limit = _asInt(raw['limit']);
    final search = raw['search'] as String?;
    final terms = searchTerms(search);
    Map<String, List<String>>? tagFilters;
    Map<String, Set<String>>? tagsSet;
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key.length != 2 || key.codeUnitAt(0) != 0x23) continue;
      final letter = key[1];
      final rawValues = entry.value;
      final List<String> values;
      final Set<String> valueSet;
      if (rawValues == null) {
        values = const [];
        valueSet = const {};
      } else {
        values = <String>[];
        valueSet = <String>{};
        // Hashtags are indexed lowercased (NIP-24 asks
        // clients for lowercase; relays accept any case
        // and normalize), so `#t` values normalize too:
        // `#t: [Bitcoin]` and `#t: [bitcoin]` match the
        // same events, stored and live.
        final lowercaseValues = key == '#t';
        final list = rawValues as List;
        for (var i = 0; i < list.length; i++) {
          final e = list[i];
          var v = e is String ? e : e.toString();
          if (lowercaseValues) v = v.toLowerCase();
          if (valueSet.add(v)) values.add(v);
        }
      }
      (tagFilters ??= {})[letter] = values;
      (tagsSet ??= {})[letter] = valueSet;
    }
    return (
      ids: ids,
      authors: authors,
      kinds: kinds,
      since: since,
      until: until,
      limit: limit,
      search: search,
      terms: terms,
      tagFilters: tagFilters ?? {},
      exactIds: exactIds,
      prefixIds: prefixIds,
      exactAuthors: exactAuthors,
      prefixAuthors: prefixAuthors,
      kindsSet: kindsSet,
      tagsSet: tagsSet ?? const {},
    );
  }

  static int? _asInt(Object? v) => v is int ? v : (v as num?)?.toInt();

  // ids/authors: deduplicated values (first appearance),
  // the exact-hex64 set and the short prefixes, in one
  // pass. The exact set deduplicates hex64 values itself;
  // prefixes and over-long values deduplicate against
  // their own short lists, switching to a set past 16 so a
  // filter with 1,000 prefixes stays linear.
  static (List<String>?, Set<String>?, List<String>) _hexList(Object? raw) {
    if (raw == null) return (null, null, const []);
    final list = raw as List;
    final values = <String>[];
    final exact = <String>{};
    List<String>? prefixes;
    List<String>? overLong;
    Set<String>? seenShort;
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      final v = e is String ? e : e.toString();
      if (v.length == 64) {
        if (exact.add(v)) values.add(v);
        continue;
      }
      if (seenShort != null) {
        if (!seenShort.add(v)) continue;
      } else if ((prefixes?.contains(v) ?? false) ||
          (overLong?.contains(v) ?? false)) {
        continue;
      }
      values.add(v);
      if (v.length < 64) {
        (prefixes ??= <String>[]).add(v);
      } else {
        (overLong ??= <String>[]).add(v);
      }
      if (seenShort == null &&
          (prefixes?.length ?? 0) + (overLong?.length ?? 0) > 16) {
        seenShort = {...?prefixes, ...?overLong};
      }
    }
    return (values, exact, prefixes ?? const []);
  }

  /// [filters] with copies of the same filter removed (see
  /// above): the first occurrence stays and the order of the
  /// rest is unchanged. With 0 or 1 filters the list is
  /// returned as is.
  static List<Filter> withoutDuplicates(List<Filter> filters) {
    if (filters.length < 2) return filters;
    final unique = <Filter>[];
    for (final f in filters) {
      if (!unique.any(f.sameAs)) unique.add(f);
    }
    return unique;
  }

  /// True when this filter matches exactly the same events
  /// as [other] and returns the same ones: same ids, authors,
  /// kinds and tags as sets, same since/until/limit and same
  /// search terms (the raw `search` may differ in case or
  /// spacing without changing the meaning; see
  /// search.dart).
  bool sameAs(Filter other) {
    if (since != other.since ||
        until != other.until ||
        limit != other.limit ||
        !_sameHex(ids, other.ids, _exactIds, other._exactIds) ||
        !_sameHex(authors, other.authors, _exactAuthors, other._exactAuthors) ||
        !_sameSet(_kindsSet, other._kindsSet) ||
        !_sameValues(terms, other.terms) ||
        _tagsSet.length != other._tagsSet.length) {
      return false;
    }
    for (final entry in _tagsSet.entries) {
      if (!_sameSet(entry.value, other._tagsSet[entry.key])) {
        return false;
      }
    }
    return true;
  }

  // ids/authors: when every value is exact hex64 (the
  // usual case) the sets built at parse time compare
  // directly, instead of building a fresh `a.toSet()` per
  // comparison — measured AOT, `sameAs` on 100 authors
  // drops ~8.0 to ~2.7 µs and deduplicating 10 copies of
  // that filter ~72 to ~25 µs. With prefixes or over-long
  // values mixed in, fall back to the list comparison.
  static bool _sameHex(
    List<String>? a,
    List<String>? b,
    Set<String>? exactA,
    Set<String>? exactB,
  ) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    if (a.length == exactA!.length && b.length == exactB!.length) {
      return exactA.containsAll(exactB);
    }
    return _sameValues(a, b);
  }

  // The lists already come deduplicated from the
  // constructor: same length and one-way containment is
  // enough for sets. Equal in the same order (copies of a
  // filter as sent) is checked element by element first,
  // which needs no set at all; a different order falls
  // back to the set containment.
  static bool _sameValues(List<String>? a, List<String>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return a.toSet().containsAll(b);
    }
    return true;
  }

  static bool _sameSet<T>(Set<T>? a, Set<T>? b) => a == null || b == null
      ? a == b
      : a.length == b.length && a.containsAll(b);

  static bool _matchesHex(
    Set<String>? exact,
    List<String> prefixes,
    String value,
  ) =>
      (exact?.contains(value) ?? false) ||
      prefixes.any((prefix) => value.startsWith(prefix));

  // Per-event cache (weak key: dies with the event): the
  // search index and the tag state are built once and
  // reused by every filter testing that event, instead of
  // re-lowercasing/re-scanning per subscription.
  static final _searchIndex = Expando<_SearchIndex>('searchIndex');
  static final _tagsByLetter = Expando<_EventTags>('tagsByLetter');

  /// Whether event [e] matches this filter: every present
  /// field must match (ids/authors by exact hex64 or prefix,
  /// kinds, the since/until window, every search term in the
  /// content, and at least one accepted value per `#x` tag
  /// letter). `limit` does not take part; it only caps how
  /// many stored events a query returns.
  bool matches(Event e) {
    if (ids != null && !_matchesHex(_exactIds, _prefixIds, e.id)) {
      return false;
    }
    if (authors != null &&
        !_matchesHex(_exactAuthors, _prefixAuthors, e.pubkey)) {
      return false;
    }
    if (_kindsSet != null && !_kindsSet.contains(e.kind)) return false;
    if (since != null && e.createdAt < since!) return false;
    if (until != null && e.createdAt > until!) return false;
    if (terms.isNotEmpty) {
      final searchIndex = _searchIndex[e] ??= _SearchIndex(e.content);
      for (final term in terms) {
        if (!searchIndex.contains(term)) return false;
      }
    }
    if (_tagsSet.isNotEmpty) {
      final tagList = _tagList ??= [
        for (final entry in _tagsSet.entries) (entry.key, entry.value),
      ];
      // The first two tag consultations on an event scan
      // its tags directly, letter by letter with early
      // exit; only from the third on are the per-letter
      // value sets built (just the letters asked for) and
      // cached on the event. Building the whole
      // tags-by-letter map up front charged every event
      // for letters nobody asked about: measured AOT
      // before/after (external bench, fresh
      // event per round), one #p filter on a 100-tag
      // event drops ~10.9 to ~1.6 µs and ten such filters
      // ~12.4 to ~6.1; with 100 filters on the same event
      // the cached sets still win (3-tag note ~19.5 to
      // ~12.7 µs), so the cache stays, it is just built
      // when it pays. Same semantics either way: a letter
      // matches when some
      // tag of that letter carries an accepted value
      // (`t` lowercased on both sides), and a present but
      // empty value list matches nothing.
      final state = _tagsByLetter[e] ??= _EventTags();
      var byLetter = state.byLetter;
      if (byLetter == null && ++state.lookups >= 3) {
        byLetter = state.byLetter = <String, Set<String>>{};
      }
      if (byLetter == null) {
        for (final (letter, values) in tagList) {
          if (!_matchesTagDirect(e.tags, letter, values)) return false;
        }
      } else {
        for (final (letter, values) in tagList) {
          if (values.isEmpty) return false;
          var eventValues = byLetter[letter];
          if (eventValues == null) {
            eventValues = _valuesForLetter(e.tags, letter);
            byLetter[letter] = eventValues;
          }
          if (!_intersect(eventValues, values)) return false;
        }
      }
    }
    return true;
  }

  // Direct scan for one letter: some tag named [letter]
  // carries a value in [values] (`t` values lowercased,
  // as at parse time). Empty [values] matches nothing
  // without scanning.
  static bool _matchesTagDirect(
    List<List<String>> tags,
    String letter,
    Set<String> values,
  ) {
    if (values.isEmpty) return false;
    if (letter == 't') {
      for (final t in tags) {
        if (t.length >= 2 &&
            t[0] == 't' &&
            values.contains(t[1].toLowerCase())) {
          return true;
        }
      }
    } else {
      for (final t in tags) {
        if (t.length >= 2 && t[0] == letter && values.contains(t[1])) {
          return true;
        }
      }
    }
    return false;
  }

  // Every value the event carries for [letter] (`t`
  // lowercased), for the cached path in [matches].
  static Set<String> _valuesForLetter(List<List<String>> tags, String letter) {
    final values = <String>{};
    if (letter == 't') {
      for (final t in tags) {
        if (t.length >= 2 && t[0] == 't') values.add(t[1].toLowerCase());
      }
    } else {
      for (final t in tags) {
        if (t.length >= 2 && t[0] == letter) values.add(t[1]);
      }
    }
    return values;
  }

  // Whether the two sets share a value, walking the
  // smaller one: the event can carry 2,000 tags of the
  // same letter.
  static bool _intersect(Set<String> eventValues, Set<String> values) {
    if (eventValues.length <= values.length) {
      for (final v in eventValues) {
        if (values.contains(v)) return true;
      }
    } else {
      for (final v in values) {
        if (eventValues.contains(v)) return true;
      }
    }
    return false;
  }
}

/// Per-event tag state for [Filter.matches], cached on
/// the event via Expando (weak key: dies with it): how
/// many tag consultations it has served, and, from the
/// third on, the value set of each letter asked for.
class _EventTags {
  int lookups = 0;
  Map<String, Set<String>>? byLetter;
}

/// Per-event search index for live broadcast: the
/// lowercased content, the cached result per term and,
/// from the third distinct term on, a 2^18-bit bitset with
/// the content's uni/bi/trigrams. Building it costs less
/// than two `contains` scans of large content
/// (external bench: 32 KiB, bitset
/// ~0.31 ms against ~0.20 ms per absent scan), so with 1-2
/// terms — the honest case — it is not built and scanning
/// is direct; with hundreds of distinct terms each one is
/// discarded by looking up its n-grams in the bitset. It
/// is only a prefilter: a term that may be present is
/// confirmed with `contains`, and one that is present for
/// sure has all its n-grams in the bitset (no false
/// negatives, semantics unchanged). Hash collisions only
/// force the confirmation scan. The bitset (32 KiB) lives
/// attached to the event via Expando and dies with it.
class _SearchIndex {
  _SearchIndex(String content) : _lower = content.toLowerCase();

  final String _lower;
  final _seen = <String, bool>{};
  Uint8List? _bits;
  var _scans = 0;

  bool contains(String term) {
    final seen = _seen[term];
    if (seen != null) return seen;
    if (_bits == null && _scans >= 2) _build();
    final bool present;
    if (_bits != null && !_mayContain(term)) {
      present = false;
    } else {
      _scans++;
      present = _lower.contains(term);
    }
    _seen[term] = present;
    return present;
  }

  // Hash domain-separated by n-gram size: a unigram, a
  // bigram and a trigram sharing code units do not share a
  // bit except by collision.
  static int _hash1(int a) => (a * 0x9E3779B1 ^ 0x11) & 0x3FFFF;
  static int _hash2(int a, int b) =>
      (a * 0x9E3779B1 ^ b * 0x85EBCA6B ^ 0x22) & 0x3FFFF;
  static int _hash3(int a, int b, int c) {
    var h = a * 0x9E3779B1 ^ b * 0x85EBCA6B ^ c * 0xC2B2AE35;
    h ^= h >> 13;
    return h & 0x3FFFF;
  }

  void _build() {
    final bits = Uint8List(1 << 15);
    void put(int h) => bits[h >> 3] |= 1 << (h & 7);
    final n = _lower.length;
    for (var i = 0; i < n; i++) {
      final a = _lower.codeUnitAt(i);
      put(_hash1(a));
      if (i + 1 < n) {
        final b = _lower.codeUnitAt(i + 1);
        put(_hash2(a, b));
        if (i + 2 < n) put(_hash3(a, b, _lower.codeUnitAt(i + 2)));
      }
    }
    _bits = bits;
  }

  bool _has(int h) => _bits![h >> 3] & (1 << (h & 7)) != 0;

  /// Necessary condition for [term] to occur: all its
  /// n-grams (of its size: 1, 2 or 3) are in the content.
  /// If one is missing, the term is surely absent.
  bool _mayContain(String term) {
    final n = term.length;
    if (n == 1) return _has(_hash1(term.codeUnitAt(0)));
    if (n == 2) {
      return _has(_hash2(term.codeUnitAt(0), term.codeUnitAt(1)));
    }
    for (var i = 0; i + 2 < n; i++) {
      if (!_has(
        _hash3(
          term.codeUnitAt(i),
          term.codeUnitAt(i + 1),
          term.codeUnitAt(i + 2),
        ),
      )) {
        return false;
      }
    }
    return true;
  }
}
