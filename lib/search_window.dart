/// Bounded recent window for NIP-50 `search`: it ranks only
/// recent events in Dart and falls back to the exact FTS/LIKE
/// query for rare or old terms. Ranking every match does not
/// bound the cost, so common terms are answered from a recent
/// window ordered by relevance inside that window, while rare
/// terms keep the exact whole-history answer.
library;

import 'package:sqlite3/sqlite3.dart';

import 'sql_query.dart';
import 'sqlite_prepared.dart';

/// The recent search window, built on the store's prepared
/// statements. It serves the NIP-50 `search` field for common
/// terms without ranking the whole history; see
/// [searchWindowRows] for when it answers and when it
/// declines so the exact query runs instead.
class SearchWindow {
  /// Creates the window over the given prepared statements,
  /// which it reuses for every window and result query.
  SearchWindow(this._prepared);

  final PreparedStatements _prepared;

  /// Recent-window rows for a NIP-50 `search`, or null when the
  /// caller must fall back to the exact query. [columns] is
  /// the column list to serve, [query] the filter already
  /// translated to SQL (its search terms are matched here),
  /// [gate] and [groupGate] the privacy and group gate clauses
  /// with their parameters, and [limit] the requested limit.
  ///
  /// Ranking every match does not bound the cost: with 60,000
  /// seeded kind 1 events, a common term cost about 125 ms per
  /// REQ with limit 10 even with FTS (bm25 scores all 60,000
  /// candidates; the MATCH alone enumerates for about 22 ms)
  /// and a short common one (`de`, with no trigrams) about
  /// 150 ms of LIKE scan plus relevance, all on the main
  /// thread and repeatable 20 times per second per connection.
  /// Here the most recent events matching the rest of the
  /// filter are fetched instead (a window of 1,000, or 2,000
  /// when the limit is large, served by the created_at index)
  /// and the terms are tested and ranked in Dart by
  /// occurrences, the same relevance as the short path. When
  /// the window already holds `limit + 1` matches that is
  /// enough: ordering is by relevance inside the recent
  /// window, not over the whole history, which is the
  /// trade-off that bounds the cost to the window (fetched in
  /// batches from 100, so a very common term never fetches
  /// the whole window). If the window runs out unfilled, the
  /// answer is exact anyway. Only when a full window is not
  /// enough (a rare or old term) does this return null and
  /// the exact FTS/LIKE query run, which is cheap in that
  /// case because there are few matches to rank. An empty
  /// list means the window was exhausted with no matches.
  List<Row>? searchWindowRows({
    required String columns,
    required SqlQuery query,
    required String gate,
    required List<Object?> gateParams,
    required String groupGate,
    required List<Object?> groupGateParams,
    required int limit,
  }) {
    final window = limit <= 100 ? 1000 : 2000;
    // In batches: a very common term fills the limit from the
    // 200 most recent events and never pays for the whole
    // window; a rare one extends to the full window before
    // falling back to the exact query (fetching 1,000 contents
    // cost about 3 ms even when the term appeared 6 times in
    // the whole database).
    final first = limit + 1 < 100 ? 100 : limit + 1;
    // (relevance, created_at, id) of each match.
    final matches = <(int, int, String)>[];
    var examined = 0;
    var exhausted = false;
    for (final upTo in [first, window]) {
      if (upTo <= examined) continue;
      final recent = _prepared.selectPrepared(
        'SELECT events.id AS id, events.created_at AS created_at, '
        'events.content AS content FROM events '
        'WHERE ${query.whereWithoutSearch} AND $gate AND $groupGate '
        'ORDER BY events.created_at DESC, events.id ASC LIMIT ? OFFSET ?',
        [
          ...query.paramsWithoutSearch,
          ...gateParams,
          ...groupGateParams,
          upTo - examined,
          examined,
        ],
      );
      if (recent.length < upTo - examined) exhausted = true;
      examined += recent.length;
      for (final row in recent) {
        // SQLite LIKE lowercases ASCII only and the terms
        // already arrive lowercased: lowercasing the same way
        // in Dart gives the same literal-substring semantics
        // as the exact path.
        final lowered = _lowerAscii(row['content'] as String);
        var relevance = 0;
        var matchesAll = true;
        for (final term in query.terms) {
          final occurrences = _occurrences(lowered, term);
          if (occurrences == 0) {
            matchesAll = false;
            break;
          }
          relevance += occurrences;
        }
        if (matchesAll) {
          matches.add((
            relevance,
            row['created_at'] as int,
            row['id'] as String,
          ));
        }
      }
      if (exhausted || matches.length >= limit + 1) break;
      // None in the first batch: the term is rare (or old), so
      // extending the window only adds fetch before the exact
      // query, which with few matches is already cheap via
      // FTS.
      if (matches.isEmpty) return null;
    }
    if (!exhausted && matches.length < limit + 1) {
      return null; // rare/old: let the exact query handle it
    }
    matches.sort((a, b) {
      var c = b.$1.compareTo(a.$1);
      if (c != 0) return c;
      c = b.$2.compareTo(a.$2);
      return c != 0 ? c : a.$3.compareTo(b.$3);
    });
    final ids = [for (final m in matches.take(limit + 1)) m.$3];
    if (ids.isEmpty) return const [];
    // The requested columns only for the rows actually served
    // (building JSON for all 1,000 window rows would cost
    // more than the window itself). The gates were already
    // applied while building the window and all of this is
    // synchronous.
    final marks = List.filled(ids.length, '?').join(', ');
    final rows = _prepared.selectPrepared(
      'SELECT $columns FROM events WHERE events.id IN ($marks)',
      ids,
    );
    final byId = {for (final row in rows) row['id'] as String: row};
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  /// ASCII-only lowercasing, like SQLite `lower()` and LIKE:
  /// non-ASCII letters keep their case, so Dart matching
  /// agrees with the exact SQL path.
  static String _lowerAscii(String s) {
    List<int>? units;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c >= 0x41 && c <= 0x5A) {
        units ??= s.codeUnits.toList();
        units[i] = c + 32;
      }
    }
    return units == null ? s : String.fromCharCodes(units);
  }

  /// Characters [term] occupies in [lowered] without
  /// overlapping: the same count as the SQL relevance
  /// expression, so window ranking matches exact ranking.
  static int _occurrences(String lowered, String term) {
    var total = 0;
    var from = 0;
    while (true) {
      final i = lowered.indexOf(term, from);
      if (i < 0) return total;
      total += term.length;
      from = i + term.length;
    }
  }
}
