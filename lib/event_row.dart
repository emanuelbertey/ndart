/// Converts one row of the `events` table into an [Event].
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'event.dart';

/// The event JSON assembled by SQLite with one `printf`
/// instead of `json_object` or a `||` chain: the stored
/// tags text already is `jsonEncode(tags)` (event.dart
/// tagsJson), so it embeds as-is, `json_quote` escapes the
/// content exactly like `json_object` did, and
/// id/pubkey/sig are hex, safe unescaped; a `%` in tags or
/// content is an argument, never part of the format. The
/// `||` chain allocated one intermediate string per piece
/// (13 per event); `printf` builds the reply in one pass:
/// cold latest_100 ~199 to ~180 us and latest_500 ~970 to
/// ~882 in process, latest_1 unchanged, bytes identical
/// over 501 events (.tmp/bench_printf.dart, AOT, 13,000
/// events). This is the expression that fills the `raw`
/// column at insert and backfill time (sqlite_prepared.dart,
/// sqlite_schema.dart) and the fallback for rows whose `raw`
/// is still NULL (sqlite_queries.dart), so every path serves
/// byte-identical JSON.
const storedEventJsonSql = 'printf(\'{"id":"%s","pubkey":"%s",'
    '"created_at":%d,"kind":%d,"tags":%s,"content":%s,'
    '"sig":"%s"}\', events.id, events.pubkey, '
    'events.created_at, events.kind, events.tags, '
    'json_quote(events.content), events.sig)';

/// Builds an [Event] from a row of the `events` table.
///
/// The row must carry the `id`, `pubkey`, `created_at`, `kind`,
/// `tags`, `content` and `sig` columns. The `tags` column is
/// stored as JSON text and is decoded back into the list of
/// string lists the event carries; every tag value is turned
/// into a string, so numbers stored in the JSON come back as
/// their decimal text.
Event eventFromRow(Row f) => Event(
      id: f['id'] as String,
      pubkey: f['pubkey'] as String,
      createdAt: f['created_at'] as int,
      kind: f['kind'] as int,
      tags: decodeStoredTags(f['tags'] as String),
      content: f['content'] as String,
      sig: f['sig'] as String,
    );

/// Decodes the `tags` column back into string lists.
///
/// The column is only ever written by `Event.tagsJson`, so it
/// is always a JSON array of arrays of strings, and decoding
/// that shape directly costs about a third less than the
/// generic `jsonDecode` plus a `toString` per value (AOT:
/// a 3-tag note ~1.15 to ~0.72 us, 20 tags ~7.4 to ~4.9 us,
/// per stored event a REQ returns). Anything that is not
/// exactly that shape — numbers, booleans, nulls, malformed
/// JSON, a raw control character — falls back to the generic
/// decode, so values come back (or throw) exactly as before.
List<List<String>> decodeStoredTags(String text) =>
    _decodeStringArrays(text) ??
    [
      for (final t in jsonDecode(text) as List)
        [for (final v in t as List) v.toString()],
    ];

/// The first `d` tag value in the stored `tags` column ('' when
/// there is none): the same value as `Event.dIdentifier`
/// without building the event.
///
/// The column is only ever written by `Event.tagsJson`, so
/// this scans that array-of-string-arrays shape directly and
/// materializes only the `d` value instead of `jsonDecode`
/// building every tag list and string (AOT: a 3-tag addressable
/// ~0.60 to ~0.16 us, 20 tags ~5.5 to ~2.4 us, per candidate
/// row a replaceable save or a coordinate deletion confirms).
/// The whole text is still validated as that shape — escapes
/// and raw controls included — so anything else (numbers, a
/// malformed tail after the `d`, invalid JSON) falls back to
/// the generic decode and returns or throws exactly as before.
String dIdentifierFromStoredTags(String text) {
  final fast = _scanFirstD(text);
  if (fast != null) return fast;
  for (final t in jsonDecode(text) as List) {
    final tag = t as List;
    if (tag.length >= 2 && tag[0] == 'd') return tag[1] as String;
  }
  return '';
}

/// Whether the stored `tags` column [text] holds exactly
/// [tags], compared in place without building the stored
/// lists: the exact-duplicate check runs this on every
/// re-published event, and `jsonDecode` building every tag
/// list and string just to compare them cost ~0.94 us on a
/// 3-tag note, ~6.5 us at 20 tags and ~60 us at 200, against
/// ~0.49, ~4.1 and ~40 us for this scan (AOT, same binary,
/// external bench; decoding through
/// [decodeStoredTags] and comparing, and serializing with
/// `Event.tagsJson` for a string equality, were both slower
/// than this scan, and comparing value by value with a
/// code-unit loop was slower than `startsWith`). The whole text is validated as an array
/// of arrays of strings before answering, escapes and raw
/// controls included, so a malformed tail after a differing
/// value still falls back instead of answering early.
/// Returns null when [text] is anything else — numbers,
/// booleans, nulls, malformed JSON — and the caller runs
/// the generic decode comparison, same result or same
/// error as before.
bool? storedTagsEqual(String text, List<List<String>> tags) {
  final s = text;
  final n = s.length;
  int skipWs(int i) =>
      i < n && s.codeUnitAt(i) <= 0x20 ? _skipWhitespace(s, i) : i;
  var i = _skipWhitespace(s, 0);
  if (i >= n || s.codeUnitAt(i) != 0x5B) return null;
  i = skipWs(i + 1);
  var equal = true;
  var tagIndex = 0;
  if (i < n && s.codeUnitAt(i) == 0x5D) {
    return skipWs(i + 1) == n ? tags.isEmpty : null;
  }
  while (true) {
    if (i >= n || s.codeUnitAt(i) != 0x5B) return null;
    i = skipWs(i + 1);
    final expected = tagIndex < tags.length ? tags[tagIndex] : null;
    if (expected == null) equal = false;
    var index = 0;
    if (i < n && s.codeUnitAt(i) == 0x5D) {
      i++;
      if (expected != null && expected.isNotEmpty) equal = false;
    } else {
      while (true) {
        if (i >= n || s.codeUnitAt(i) != 0x22) return null;
        final start = i + 1;
        var j = start;
        var escapes = false;
        while (j < n) {
          final c = s.codeUnitAt(j);
          if (c == 0x22) break;
          if (c < 0x20) return null;
          if (c == 0x5C) {
            escapes = true;
            if (j + 1 >= n) return null;
            final e = s.codeUnitAt(j + 1);
            if (e == 0x75) {
              if (j + 5 >= n) return null;
              for (var k = 2; k < 6; k++) {
                if (!_isHexDigit(s.codeUnitAt(j + k))) return null;
              }
              j += 6;
              continue;
            }
            if (e != 0x22 &&
                e != 0x5C &&
                e != 0x2F &&
                e != 0x62 &&
                e != 0x66 &&
                e != 0x6E &&
                e != 0x72 &&
                e != 0x74) {
              return null;
            }
            j += 2;
            continue;
          }
          j++;
        }
        if (j >= n) return null;
        if (equal) {
          if (expected == null || index >= expected.length) {
            equal = false;
          } else if (!escapes) {
            final want = expected[index];
            if (j - start != want.length || !s.startsWith(want, start)) {
              equal = false;
            }
          } else {
            final decoded = _decodeEscaped(s, start, j);
            if (decoded == null) return null;
            if (decoded != expected[index]) equal = false;
          }
        }
        index++;
        i = skipWs(j + 1);
        if (i < n && s.codeUnitAt(i) == 0x2C) {
          i = skipWs(i + 1);
          continue;
        }
        if (i < n && s.codeUnitAt(i) == 0x5D) {
          i++;
          break;
        }
        return null;
      }
      if (expected != null && index != expected.length) equal = false;
    }
    tagIndex++;
    i = skipWs(i);
    if (i < n && s.codeUnitAt(i) == 0x2C) {
      i = skipWs(i + 1);
      continue;
    }
    if (i < n && s.codeUnitAt(i) == 0x5D) {
      i++;
      break;
    }
    return null;
  }
  if (skipWs(i) != n) return null;
  return equal && tagIndex == tags.length;
}

bool _isHexDigit(int h) =>
    (h >= 0x30 && h <= 0x39) ||
    (h >= 0x61 && h <= 0x66) ||
    (h >= 0x41 && h <= 0x46);

/// Scans [s] as a JSON array of arrays of strings and returns
/// the second element of the first tag whose first element is
/// `d` ('' when there is none), or null if [s] is anything
/// else. Only that value is materialized; every other string
/// is validated and skipped in place. The whitespace skip only
/// runs when the current character could be whitespace: the
/// stored column has none, and calling it at every boundary
/// cost about a third of the scan (measured AOT).
String? _scanFirstD(String s) {
  final n = s.length;
  int skipWs(int i) =>
      i < n && s.codeUnitAt(i) <= 0x20 ? _skipWhitespace(s, i) : i;
  var i = _skipWhitespace(s, 0);
  if (i >= n || s.codeUnitAt(i) != 0x5B) return null;
  i = skipWs(i + 1);
  String? found;
  if (i < n && s.codeUnitAt(i) == 0x5D) {
    return skipWs(i + 1) == n ? '' : null;
  }
  while (true) {
    if (i >= n || s.codeUnitAt(i) != 0x5B) return null;
    i = skipWs(i + 1);
    var index = 0;
    var isD = false;
    if (i < n && s.codeUnitAt(i) == 0x5D) {
      i++;
    } else {
      while (true) {
        if (i >= n || s.codeUnitAt(i) != 0x22) return null;
        final start = i + 1;
        var j = start;
        var escapes = false;
        while (j < n) {
          final c = s.codeUnitAt(j);
          if (c == 0x22) break;
          if (c < 0x20) return null;
          if (c == 0x5C) {
            escapes = true;
            if (j + 1 >= n) return null;
            final e = s.codeUnitAt(j + 1);
            if (e == 0x75) {
              if (j + 5 >= n) return null;
              for (var k = 2; k < 6; k++) {
                if (!_isHexDigit(s.codeUnitAt(j + k))) return null;
              }
              j += 6;
              continue;
            }
            if (e != 0x22 &&
                e != 0x5C &&
                e != 0x2F &&
                e != 0x62 &&
                e != 0x66 &&
                e != 0x6E &&
                e != 0x72 &&
                e != 0x74) {
              return null;
            }
            j += 2;
            continue;
          }
          j++;
        }
        if (j >= n) return null;
        if (index == 0) {
          // `d` itself, or an escaped spelling of it.
          isD = !escapes
              ? j - start == 1 && s.codeUnitAt(start) == 0x64
              : _decodeEscaped(s, start, j) == 'd';
        } else if (index == 1 && isD && found == null) {
          found = escapes ? _decodeEscaped(s, start, j) : s.substring(start, j);
          if (found == null) return null;
        }
        index++;
        i = skipWs(j + 1);
        if (i < n && s.codeUnitAt(i) == 0x2C) {
          i = skipWs(i + 1);
          continue;
        }
        if (i < n && s.codeUnitAt(i) == 0x5D) {
          i++;
          break;
        }
        return null;
      }
    }
    i = skipWs(i);
    if (i < n && s.codeUnitAt(i) == 0x2C) {
      i = skipWs(i + 1);
      continue;
    }
    if (i < n && s.codeUnitAt(i) == 0x5D) {
      i++;
      break;
    }
    return null;
  }
  return skipWs(i) == n ? (found ?? '') : null;
}

int _skipWhitespace(String s, int i) {
  final n = s.length;
  while (i < n) {
    final c = s.codeUnitAt(i);
    if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
      i++;
    } else {
      break;
    }
  }
  return i;
}

/// Decodes a JSON string body `s[start..end)` known to contain
/// a backslash. Returns null on an invalid escape or a raw
/// control character, so the caller falls back.
String? _decodeEscaped(String s, int start, int end) {
  final buf = StringBuffer();
  var i = start;
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c < 0x20) return null;
    if (c != 0x5C) {
      // Copy the plain run up to the next backslash.
      var j = i + 1;
      while (j < end) {
        final d = s.codeUnitAt(j);
        if (d == 0x5C || d < 0x20) break;
        j++;
      }
      buf.write(s.substring(i, j));
      i = j;
      continue;
    }
    if (i + 1 >= end) return null;
    final e = s.codeUnitAt(i + 1);
    i += 2;
    switch (e) {
      case 0x22:
        buf.writeCharCode(0x22);
      case 0x5C:
        buf.writeCharCode(0x5C);
      case 0x2F:
        buf.writeCharCode(0x2F);
      case 0x62:
        buf.writeCharCode(0x08);
      case 0x66:
        buf.writeCharCode(0x0C);
      case 0x6E:
        buf.writeCharCode(0x0A);
      case 0x72:
        buf.writeCharCode(0x0D);
      case 0x74:
        buf.writeCharCode(0x09);
      case 0x75:
        if (i + 4 > end) return null;
        var v = 0;
        for (var k = 0; k < 4; k++) {
          final h = s.codeUnitAt(i + k);
          final d = h >= 0x30 && h <= 0x39
              ? h - 0x30
              : h >= 0x61 && h <= 0x66
                  ? h - 0x61 + 10
                  : h >= 0x41 && h <= 0x46
                      ? h - 0x41 + 10
                      : -1;
          if (d < 0) return null;
          v = v * 16 + d;
        }
        i += 4;
        buf.writeCharCode(v);
      default:
        return null;
    }
  }
  return buf.toString();
}

/// Parses `text` as a JSON array of arrays of strings, or
/// returns null if it is anything else. The whitespace skip
/// only runs when the current character could be whitespace:
/// the stored column has none, and calling it at every
/// boundary cost about a fifth of the decode (measured AOT,
/// external bench, alternating rounds: 3 tags
/// ~1.40 to ~1.10 us, 20 tags ~8.88 to ~7.03 us and 200
/// ~84.4 to ~78.5 us per stored event a REQ returns), the
/// same guard the two scans above already use.
List<List<String>>? _decodeStringArrays(String s) {
  final n = s.length;
  int skipWs(int i) =>
      i < n && s.codeUnitAt(i) <= 0x20 ? _skipWhitespace(s, i) : i;
  var i = _skipWhitespace(s, 0);
  if (i >= n || s.codeUnitAt(i) != 0x5B) return null;
  i = skipWs(i + 1);
  final out = <List<String>>[];
  if (i < n && s.codeUnitAt(i) == 0x5D) {
    return skipWs(i + 1) == n ? out : null;
  }
  while (true) {
    if (i >= n || s.codeUnitAt(i) != 0x5B) return null;
    i = skipWs(i + 1);
    final tag = <String>[];
    if (i < n && s.codeUnitAt(i) == 0x5D) {
      i++;
    } else {
      while (true) {
        if (i >= n || s.codeUnitAt(i) != 0x22) return null;
        final start = i + 1;
        // Scan for the closing quote, noting escapes and
        // rejecting raw control characters, in one pass. An
        // escaped quote is skipped over, never taken as the
        // end.
        var j = start;
        var escapes = false;
        while (j < n) {
          final c = s.codeUnitAt(j);
          if (c == 0x22) break;
          if (c == 0x5C) {
            escapes = true;
            j += 2;
            continue;
          }
          if (c < 0x20) return null;
          j++;
        }
        if (j >= n) return null;
        final String value;
        if (!escapes) {
          value = s.substring(start, j);
        } else {
          final v = _decodeEscaped(s, start, j);
          if (v == null) return null;
          value = v;
        }
        tag.add(value);
        i = skipWs(j + 1);
        if (i < n && s.codeUnitAt(i) == 0x2C) {
          i = skipWs(i + 1);
          continue;
        }
        if (i < n && s.codeUnitAt(i) == 0x5D) {
          i++;
          break;
        }
        return null;
      }
    }
    out.add(tag);
    i = skipWs(i);
    if (i < n && s.codeUnitAt(i) == 0x2C) {
      i = skipWs(i + 1);
      continue;
    }
    if (i < n && s.codeUnitAt(i) == 0x5D) {
      i++;
      break;
    }
    return null;
  }
  return skipWs(i) == n ? out : null;
}
