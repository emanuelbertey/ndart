/// Choosing which tag letter drives a query with several
/// letters (`#t` plus `#p`): walk the (name, value,
/// created_at DESC, event_id) index of the rarest letter
/// and probe the others by primary key, instead of
/// materializing each letter's ids and sorting before the
/// LIMIT. Rarity is measured, not guessed from the letter:
/// a count over the index bounded by [tagCountCap] rows.
/// If every letter is common the counts tie at the cap and
/// the first one drives: a dense intersection is cut short
/// by the LIMIT, a disjoint one walks a whole letter while
/// probing the other by primary key.
library;

import 'sql_query.dart';
import 'filter.dart';
import 'sqlite_prepared.dart';

/// Cap for the per-letter rarity count: enough to tell a
/// rare letter from a common one without walking it whole;
/// each next letter is also bounded by what is already
/// known of the best one.

const tagCountCap = 8193;

/// The driving letter among [letters] (all with values): the
/// one with the lowest bounded count, among those able to
/// drive by branches ([maxTagBranchValues] values at most;
/// a letter with hundreds of values stays an EXISTS probed
/// by primary key). Null when none can drive and the usual
/// `where` applies. With a single letter nothing is
/// counted: it is the driver, as before this file existed.

(String, List<String>)? drivingLetter(
  PreparedStatements prepared,
  List<(String, List<String>)> letters, {
  (int, int)? generation,
}) {
  final candidates = [
    for (final letter in letters)
      if (letter.$2.length <= maxTagBranchValues) letter,
  ];
  if (candidates.isEmpty) return null;
  if (letters.length == 1) return candidates.single;
  // One generation read for every letter's count, and
  // each count cached under it (sqlite_prepared.dart,
  // boundedCount): the walks repeat on every cold query
  // with several letters while nothing was written.
  final gen = generation ?? prepared.generation();
  (String, List<String>)? best;
  var bestCount = tagCountCap;
  for (final letter in candidates) {
    // Count only up to bestCount: reaching the cap means
    // it is no rarer than the best known, total unneeded.
    final count = prepared.boundedCount(
      'SELECT count(*) AS c FROM (SELECT 1 FROM event_tags '
      'WHERE name = ? AND value IN '
      '(${List.filled(letter.$2.length, '?').join(', ')}) '
      'LIMIT $bestCount)',
      [letter.$1, ...letter.$2],
      generation: gen,
    );
    if (best == null || count < bestCount) {
      best = letter;
      bestCount = count;
      if (count == 0) break; // Nothing can be rarer than zero.
    }
  }
  return best;
}

/// How the non-driving letters are probed without
/// materializing their ids: a single-value letter becomes
/// a JOIN against the event_tags primary key (event_id,
/// name, value) — at most one row per event, so no
/// duplicates — and a multi-value letter becomes an EXISTS
/// over the same key (a JOIN would multiply an event
/// carrying two accepted values and eat the LIMIT).
/// Returns the JOINs for the FROM clause (with their
/// parameters, which come before the WHERE ones in the
/// SQL) and the EXISTS condition for the WHERE clause
/// (with its own). The probes reference
/// `$driverRef.event_id`, not `events.id`, so the planner
/// probes the other letter before fetching the event and
/// only fetches it when it matches. [driverRef] is the
/// driving walk's alias: `event_tags` on the plain path,
/// the capped candidate subquery (`cand`) on the
/// overlapping-values exclusion branches, which replace
/// the walk with that subquery.

({
  String joins,
  List<Object?> paramsJoins,
  String where,
  List<Object?> whereParams,
})
probeOtherLetters(
  List<(String, List<String>)> letters,
  (String, List<String>) driver, {
  String driverRef = 'event_tags',
}) {
  final joins = StringBuffer();
  final paramsJoins = <Object?>[];
  final cond = <String>[];
  final whereParams = <Object?>[];
  var n = 0;
  for (final letter in letters) {
    if (identical(letter, driver)) continue;
    if (letter.$2.length == 1) {
      joins.write(
        ' CROSS JOIN event_tags other$n '
        'ON other$n.event_id = $driverRef.event_id '
        'AND other$n.name = ? AND other$n.value = ?',
      );
      paramsJoins.addAll([letter.$1, letter.$2.single]);
      n++;
    } else {
      cond.add(
        'EXISTS (SELECT 1 FROM event_tags other '
        'WHERE other.event_id = $driverRef.event_id '
        'AND other.name = ? AND other.value IN '
        '(${List.filled(letter.$2.length, '?').join(', ')}))',
      );
      whereParams.add(letter.$1);
      whereParams.addAll(letter.$2);
    }
  }
  return (
    joins: joins.toString(),
    paramsJoins: paramsJoins,
    where: cond.isEmpty ? '1' : cond.join(' AND '),
    whereParams: whereParams,
  );
}

/// Cap for the rarity count of the rest of the filter (see
/// [restRarerThanTag]): if a dimension of the rest
/// matches more than this, driving from events would join
/// and sort too many rows and walking the tag, cut by the
/// LIMIT, is better.

const restCountCap = 1024;

/// Whether the query should drive from `events` instead of
/// from the driving tag letter. Walking the tag probes the
/// rest of the filter on every tagged event, which is slow
/// when the tag is common but the rest is empty or rare;
/// from events, through the kind/pubkey/primary-key index,
/// the tag is probed by primary key on the few candidates
/// and only those are sorted.
///
/// The rest's rarity is estimated per dimension, not by
/// intersection: bounded counts of kinds and of exact
/// authors over their indexes (the ids count is already
/// known), and the rarest dimension wins. Counting the
/// intersection itself could scan a whole dimension probing
/// the other when each is dense but together empty; with
/// the per-dimension estimate that case keeps walking the
/// tag and the count never exceeds the cap. since/until do
/// not count: the range already bounds the tag walk through
/// its index. The private-events gate enters the count and
/// the group gate does not: it is only an estimate and
/// probing it per row would cost more than it saves. If
/// the estimate does not exceed the cap and the driving
/// letter has more matches than it (count bounded to
/// estimate + 1), events drives; if the tag is the rare
/// side, it keeps driving.

bool restRarerThanTag(
  PreparedStatements prepared,
  Filter filter,
  (String, List<String>) driver,
  String gate,
  List<Object?> gateParams, {
  (int, int)? generation,
}) {
  // The estimate walks up to restCountCap + 1 index
  // entries per dimension (~55 us for kinds[1] at the
  // cap, 2,000 events in process,
  // .tmp/bench_tagdiag.dart) on every cold tag query,
  // although it only depends on the database state and
  // the kinds/authors/gate: each count is cached under
  // the database generation (sqlite_prepared.dart,
  // boundedCount), read once here when the caller does
  // not hold it from its hot-cache lookup. Any write
  // recounts; the choice it feeds is a heuristic either
  // way, both paths return the same rows.
  // Lazy: an ids-only rest needs no count at all.
  late final gen = generation ?? prepared.generation();
  int? estimated;
  void consider(int count) {
    if (estimated == null || count < estimated!) estimated = count;
  }

  int boundedCount(String condition, List<Object?> params) =>
      prepared.boundedCount(
        'SELECT count(*) AS c FROM (SELECT 1 FROM events '
        'WHERE $condition AND $gate LIMIT ${restCountCap + 1})',
        [...params, ...gateParams],
        generation: gen,
      );
  if (filter.ids != null) consider(filter.ids!.length);
  if (filter.kinds != null && filter.kinds!.isNotEmpty) {
    consider(
      boundedCount(
        'kind IN (${List.filled(filter.kinds!.length, '?').join(', ')})',
        filter.kinds!,
      ),
    );
  }
  final authors = filter.authors;
  if (authors != null &&
      authors.isNotEmpty &&
      authors.every((a) => a.length == 64)) {
    consider(
      boundedCount(
        'pubkey IN (${List.filled(authors.length, '?').join(', ')})',
        authors,
      ),
    );
  }
  if (estimated == null || estimated! > restCountCap) return false;
  final tagCount = prepared.boundedCount(
    'SELECT count(*) AS c FROM (SELECT 1 FROM event_tags '
    'WHERE name = ? AND value IN '
    '(${List.filled(driver.$2.length, '?').join(', ')}) '
    'LIMIT ${estimated! + 1})',
    [driver.$1, ...driver.$2],
    generation: gen,
  );
  return tagCount > estimated!;
}
