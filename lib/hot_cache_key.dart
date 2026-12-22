/// The hot REQ result cache key (sqlite_queries.dart):
/// the filters plus the authenticated pubkeys and hidden
/// groups, so a private or group-gated reply is only ever
/// served to the same gate set that produced it.
///
/// The usual key is one string built by hand with length
/// prefixes instead of jsonEncode over nested lists: the
/// encoding is uniquely parseable (every list carries its
/// count, every string its length, integers are
/// comma/semicolon terminated, null is '-'), so distinct
/// filter/gate sets never share a key, and the same set
/// always builds the same key (tag letters and the
/// authenticated set sorted, as before; a set of at most
/// one needs no sort; the hidden-groups sets enter as
/// gateSetToken tokens, see below). Every hit paid the
/// jsonEncode, ~1.6-2.8 us of the ~13.5 us repeated
/// latest_1/miss hit, against ~0.6-0.8 us by hand
/// (external bench, AOT).
///
/// The common single-filter shapes (one kind, one author
/// with one kind, one kind with one tag value, no
/// ids/since/until/search) build the filter part as one
/// interpolated string instead of dozens of StringBuffer
/// writes through closures: ~0.85 to ~0.14 us for the
/// kinds-only key and ~1.08 to ~0.3 for author+kind
/// (.tmp/bench_key.dart, AOT, keys byte-identical). The
/// gate suffix is appended exactly as the general path
/// encodes it, so a fast-path key equals the key the
/// general path would build for the same query. The
/// general path collects pieces and joins them once,
/// which also beat the StringBuffer writes on the
/// measured shapes.
///
/// A filter carrying a large list (a feed of 1,000
/// authors, 1,000 ids, 1,000 tag values) breaks that
/// string key: building it joins ~2,000 pieces into a
/// 67 KB string (~99 us) and hashing it for the cache
/// map walks every character again (~174 us), so a
/// repeated 1,000-author feed paid ~345 us per hot hit
/// -- most of the way to its ~1,470 us cold query --
/// while a latest_100 hit is ~6 us (13,000/20,000
/// events in process, .tmp/bench_auth2.dart and
/// bench_key1000.dart, AOT). Those keys are [BigHotKey]
/// objects instead: a cheap hash (list lengths plus
/// first/last elements) picks the bucket and exact
/// element-by-element equality decides, which is a
/// native string compare per element (~11 us for 1,000
/// authors). Same distinctions as the string key --
/// null against empty, order, gates -- so no reply can
/// cross to a different filter or gate set; only the
/// representation changes.
library;

import 'filter.dart';
import 'sqlite_gates.dart';

/// Lists longer than this (or a search longer than
/// [_bigSearchChars]) take the [BigHotKey] form: at 32
/// hex values the string key is ~2 KB and building plus
/// hashing it is still single-digit microseconds, while
/// the object form pays its parts list either way.
const _bigListLength = 32;
const _bigSearchChars = 2048;

/// A hot-cache key for filters with a large list: the
/// canonical parts (strings for the scalar fields and
/// gates, copied lists for ids/authors/tag values/
/// authenticated, null for an absent list) compared
/// exactly, hashed cheaply. The lists are copied so a
/// caller mutating its filter or authenticated set
/// afterwards cannot move a stored entry to another
/// query, the same snapshot the string key took.
class BigHotKey {
  BigHotKey._(this._parts, this.approxBytes, this._hash);

  final List<Object?> _parts;

  /// Estimated retained bytes of the parts, for the
  /// cache byte budget (cache_lru.dart).
  final int approxBytes;

  final int _hash;

  @override
  int get hashCode => _hash;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! BigHotKey || other._hash != _hash) return false;
    final a = _parts;
    final b = other._parts;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x is List<String> && y is List<String>) {
        if (x.length != y.length) return false;
        for (var j = 0; j < x.length; j++) {
          if (x[j] != y[j]) return false;
        }
      } else if (x != y) {
        return false;
      }
    }
    return true;
  }
}

/// Estimated retained bytes of a hot-cache [key], string
/// or [BigHotKey], for the cache byte budgets.
int hotKeyBytes(Object key) =>
    key is BigHotKey ? key.approxBytes : (key as String).length;

/// The hot-cache key for [filters] under the given
/// gates: a string, or a [BigHotKey] when a list is
/// large (see the library comment).
Object hotCacheKey(
  List<Filter> filters,
  Set<String> authenticated,
  Set<String> hideGroups,
  Set<String> hideGroupMetadata,
) {
  if (_isBig(filters, authenticated)) {
    return _bigKey(filters, authenticated, hideGroups, hideGroupMetadata);
  }
  return _stringKey(filters, authenticated, hideGroups, hideGroupMetadata);
}

/// The [BigHotKey] form unconditionally: the count cache
/// (sqlite_counts.dart) decides "big" by the total values
/// across every filter, so several medium lists that no
/// single-list threshold catches still key as an object
/// there instead of one long encoded string.
BigHotKey bigHotCacheKey(
  List<Filter> filters,
  Set<String> authenticated,
  Set<String> hideGroups,
  Set<String> hideGroupMetadata,
) => _bigKey(filters, authenticated, hideGroups, hideGroupMetadata);

bool _isBig(List<Filter> filters, Set<String> authenticated) {
  if (authenticated.length > _bigListLength) return true;
  for (final f in filters) {
    if ((f.ids?.length ?? 0) > _bigListLength ||
        (f.authors?.length ?? 0) > _bigListLength ||
        (f.search?.length ?? 0) > _bigSearchChars) {
      return true;
    }
    for (final values in f.tagFilters.values) {
      if (values.length > _bigListLength) return true;
    }
  }
  return false;
}

BigHotKey _bigKey(
  List<Filter> filters,
  Set<String> authenticated,
  Set<String> hideGroups,
  Set<String> hideGroupMetadata,
) {
  final parts = <Object?>['${filters.length}:'];
  var bytes = 64;
  void listPart(List<String>? xs) {
    if (xs == null) {
      parts.add(null);
      return;
    }
    final copy = List<String>.of(xs);
    parts.add(copy);
    bytes += 56;
    for (final x in copy) {
      bytes += x.length + 24;
    }
  }

  for (final f in filters) {
    listPart(f.ids);
    listPart(f.authors);
    final kinds = f.kinds;
    final head = StringBuffer()
      ..write(kinds == null ? '-' : '${kinds.length}:')
      ..writeAll(kinds ?? const <int>[], ',')
      ..write('${f.since ?? '-'};${f.until ?? '-'};${f.limit ?? '-'};');
    parts.add(head.toString());
    bytes += head.length + 24;
    final search = f.search;
    parts.add(search);
    if (search != null) bytes += search.length + 24;
    final letters = f.tagFilters.keys.toList();
    if (letters.length > 1) letters.sort();
    parts.add('${letters.length}:');
    for (final letter in letters) {
      parts.add(letter);
      listPart(f.tagFilters[letter]);
    }
  }
  // Gates, as in _gateSuffix: the authenticated set in
  // full (sorted; it is mutated in place on AUTH, hence
  // the copy in listPart), the hidden-groups sets as
  // tokens or inline when tiny.
  listPart(authenticated.toList()..sort());
  for (final xs in [hideGroups, hideGroupMetadata]) {
    if (xs.length <= 1) {
      listPart(xs.isEmpty ? const [] : [xs.first]);
    } else {
      parts.add('#${gateSetToken(xs)};');
    }
  }
  // Cheap hash: scalar parts by value (a long search by
  // length and ends, never by walking it), list parts by
  // length and first/last element. Equal keys hash
  // equal; collisions only cost the exact comparison.
  var hash = parts.length;
  for (final part in parts) {
    if (part is List<String>) {
      hash = Object.hash(
        hash,
        part.length,
        part.isEmpty ? 0 : part.first.hashCode,
        part.isEmpty ? 0 : part.last.hashCode,
      );
    } else if (part is String) {
      hash = Object.hash(
        hash,
        part.length,
        part.length <= 64
            ? part.hashCode
            : Object.hash(part.codeUnitAt(0), part.codeUnitAt(part.length - 1)),
      );
    } else {
      hash = Object.hash(hash, null);
    }
  }
  return BigHotKey._(parts, bytes, hash);
}

String _stringKey(
  List<Filter> filters,
  Set<String> authenticated,
  Set<String> hideGroups,
  Set<String> hideGroupMetadata,
) {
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
          head =
              '1:-1:${a.length}:$a'
              '1:${kinds[0]},-;-;$limit;-0:';
        } else if (authors == null && f.tagFilters.length == 1) {
          final letter = f.tagFilters.keys.first;
          final values = f.tagFilters[letter]!;
          if (values.length == 1) {
            final v = values[0];
            head =
                '1:--1:${kinds[0]},-;-;$limit;-'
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
        return head + _gateSuffix(authenticated, hideGroups, hideGroupMetadata);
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
  parts.add(_gateSuffix(authenticated, hideGroups, hideGroupMetadata));
  return parts.join();
}

// The gate part of the string key: the authenticated set
// encoded in full (it is mutated in place on AUTH), then
// the hidden-groups sets. Those can hold every private
// group on the relay and are shared immutable (see
// gateSetToken), so they enter as a short memoized token
// instead of a fresh sort and copy of every id per
// lookup; a set of at most one id encodes inline, which
// the '#' token form can never collide with.
String _gateSuffix(
  Set<String> authenticated,
  Set<String> hideGroups,
  Set<String> hideGroupMetadata,
) {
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
