/// Deletions and tombstones: NIP-09 (kind 5), NIP-62 (vanish),
/// the NIP-40 expiration purge, and replaceable-coordinate
/// candidates. This is the SQLite side of deletion handling;
/// the relay-facing entry points live on `SqliteStore`.
library;

import 'package:sqlite3/sqlite3.dart';

import 'deletion.dart';
import 'event.dart';
import 'event_row.dart';
import 'sqlite_prepared.dart';

/// The `?, ?, ...` placeholders for an `IN` list of [n] values.
String sqlPlaceholders(int n) => List.filled(n, '?').join(', ');

/// [values] in batches of 500, so one `IN` per batch stays
/// under the bound-variable limit of any SQLite (999 on old
/// builds) even when a kind 5 carries the 2,000 tags the
/// relay limits allow.
Iterable<List<T>> sqlBatches<T>(List<T> values) sync* {
  for (var i = 0; i < values.length; i += 500) {
    yield values.sublist(i, i + 500 > values.length ? values.length : i + 500);
  }
}

/// Deletion and tombstone operations over the events tables.
///
/// One instance wraps the relay's prepared statements (every
/// statement here goes through their cache, so a repeated
/// kind 5 does not re-parse its batched SQL); `SqliteStore`
/// owns it and forwards its public deletion methods here.
class SqliteDeletions {
  /// Creates the helper over the shared prepared statements.
  SqliteDeletions(this._prepared);

  final PreparedStatements _prepared;

  // Earliest stored NIP-40 expiration, remembered so the
  // per-query purge batch can skip its probe while nothing
  // can have expired yet: the probe was ~5.4 us of every
  // cold query (latest_1/miss ~15-20 us in process,
  // .tmp/bench_purge.dart, AOT, 13,000 events). Learned from
  // MIN(expiration) after every real purge and lowered by
  // [noteStoredExpiration] on each save through this store,
  // so an event stored here can never expire unnoticed.
  // Any other write on this connection (direct SQL seeding,
  // moderation, a deletion) moves total_changes and forces
  // one probe before the memory is trusted again. A write
  // through another connection can bring an earlier
  // expiration this store never saw, so the memory is
  // trusted for at most a minute; expired events are
  // filtered in SQL either way, so that bounds only the
  // physical cleanup, never what is served.
  int? _nextExpiration;
  bool _nextExpirationKnown = false;
  int _nextExpirationCheckedAt = 0;
  int _nextExpirationChanges = -1;

  /// Lowers the remembered earliest expiration when an
  /// event with expiration [timestamp] is stored through
  /// this store. While the earliest is still unknown this
  /// does nothing: events already in the database could
  /// expire sooner, and the first purge learns the real
  /// minimum.
  void noteStoredExpiration(int? timestamp) {
    if (!_nextExpirationKnown) return;
    if (timestamp != null &&
        (_nextExpiration == null || timestamp < _nextExpiration!)) {
      _nextExpiration = timestamp;
    }
    // The save itself moved total_changes; record the new
    // value so the next query still trusts the memory.
    _nextExpirationChanges = _prepared.totalChanges();
  }

  void _refreshNextExpiration(int realNow) {
    final rows = _prepared.selectPrepared(
      'SELECT MIN(expiration) AS m FROM events '
      'WHERE expiration IS NOT NULL',
      const [],
    );
    _nextExpiration = rows.first.columnAt(0) as int?;
    _nextExpirationKnown = true;
    _nextExpirationCheckedAt = realNow;
    _nextExpirationChanges = _prepared.totalChanges();
  }

  /// Deletes many events with two DELETEs per batch instead of
  /// two unprepared statements per event, so a kind 5 with
  /// 1,000 ids (or a vanish covering an author's whole
  /// history) does not stall the main thread re-parsing the
  /// same SQL. The FTS trigger still runs per deleted row.
  void deleteEvents(List<String> ids) {
    for (final batch in sqlBatches(ids)) {
      _prepared.executePrepared(
        'DELETE FROM event_tags WHERE event_id IN (${sqlPlaceholders(batch.length)})',
        batch,
      );
      _prepared.executePrepared(
        'DELETE FROM events WHERE id IN (${sqlPlaceholders(batch.length)})',
        batch,
      );
    }
  }

  /// Rows that may share a coordinate with a replaceable event
  /// ([d] null: author plus kind is enough) or an addressable
  /// one ([d] is its identifier), optionally only those with
  /// `created_at` up to [until]. Candidates come from the
  /// `event_tags(name, value)` index instead of loading every
  /// author+kind event; the result is an exact superset and
  /// the caller confirms the first `d` tag with [dIdentifierFromStoredTags],
  /// so an event with several `d` tags is still identified by
  /// the first one. An empty [d] also covers events with no
  /// `d` tag, whose identifier is ''.
  List<Row> coordinateCandidates(
    String pubkey,
    int kind, {
    String? d,
    int? until,
  }) {
    final untilCondition = until == null ? '' : ' AND e.created_at <= ?';
    final untilParams = until == null ? const <Object?>[] : [until];
    // Through the prepared-SELECT cache, not an unprepared select:
    // this runs on every replaceable/addressable save and
    // re-parsing the SQL cost most of it. Measured with
    // an external bench (in-memory DB, 2,100 events,
    // alternating rounds, median): addressable ~20.9 ->
    // ~3.7 us, replaceable ~28.3 -> ~19.8 us, empty d (two
    // queries) ~71.6 -> ~39.4 us. Same SQL, same rows.
    if (d == null) {
      return _prepared.selectPrepared(
        'SELECT e.id, e.created_at, e.tags FROM events e '
        'WHERE e.pubkey = ? AND e.kind = ?$untilCondition',
        [pubkey, kind, ...untilParams],
      );
    }
    // JOIN from event_tags(name, value): with `id IN (SELECT ...)`
    // SQLite scanned the kind index of all 20,000 and
    // materialized every d tag (10.9 ms/query measured with
    // EXPLAIN on the bench); the JOIN enters through the tag
    // index and touches only candidates (0.019 ms).
    final withD = _prepared.selectPrepared(
      'SELECT e.id, e.created_at, e.tags FROM events e '
      'JOIN event_tags t ON t.event_id = e.id '
      "AND t.name = 'd' AND t.value = ? "
      'WHERE e.pubkey = ? AND e.kind = ?$untilCondition',
      [d, pubkey, kind, ...untilParams],
    );
    if (d.isNotEmpty) return withD;
    // Empty d: also events with no d tag (identifier '').
    return [
      ...withD,
      ..._prepared.selectPrepared(
        'SELECT e.id, e.created_at, e.tags FROM events e '
        'WHERE e.pubkey = ? AND e.kind = ?$untilCondition AND NOT EXISTS '
        "(SELECT 1 FROM event_tags t WHERE t.event_id = e.id "
        "AND t.name = 'd')",
        [pubkey, kind, ...untilParams],
      ),
    ];
  }

  /// NIP-40: deletes already-expired events from SQLite and
  /// returns how many were removed. [nowSeconds] defaults
  /// to the current time; with [limit] at most that batch is
  /// deleted (the per-query path), without it everything is
  /// purged (database open). When nothing has expired this is
  /// a single cheap probe with no write.
  // [knownTotalChanges] is total_changes() read by the
  // caller on this same connection with no write in
  // between (the hot-cache lookup just before a cold
  // query): reusing it saves the second SQL round trip
  // (~1.6 us under load, .tmp/bench_gen.dart) and proves
  // exactly what a fresh read would, since nothing wrote
  // since. Callers that awaited in between must not pass
  // it: a write meanwhile would go unseen.
  int purgeExpired([int? nowSeconds, int? limit, int? knownTotalChanges]) {
    final realNow = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final now = nowSeconds ?? realNow;
    // Per-query batch with nothing due: skip the probe.
    // Deletion is expiration < now, so an earliest
    // expiration at or after now means nothing has expired.
    // Explicit-time and unlimited purges always probe, so
    // their result is exactly what it was before.
    if (nowSeconds == null &&
        limit != null &&
        _nextExpirationKnown &&
        realNow - _nextExpirationCheckedAt < 60 &&
        (_nextExpiration == null || now <= _nextExpiration!) &&
        (knownTotalChanges ?? _prepared.totalChanges()) ==
            _nextExpirationChanges) {
      return 0;
    }
    final removed = _purgeExpired(now, limit);
    _refreshNextExpiration(realNow);
    return removed;
  }

  int _purgeExpired(int now, int? limit) {
    if (limit != null) {
      // The batch comes out through the expiration index and
      // is deleted in one transaction, like vanish: two
      // DELETEs per id batch (deleteEvents), one commit.
      final ids = [
        for (final f in _prepared.selectPrepared(
          'SELECT id FROM events WHERE expiration IS NOT NULL '
          'AND expiration < ? LIMIT ?',
          [now, limit],
        ))
          f.columnAt(0) as String,
      ];
      if (ids.isEmpty) return 0;
      _prepared.begin.execute();
      try {
        deleteEvents(ids);
        _prepared.commit.execute();
      } catch (_) {
        _prepared.rollback.execute();
        rethrow;
      }
      return ids.length;
    }
    // Fast path: with nothing expired there is no DELETE or
    // write commit on every REQ (this runs on every query).
    final anyExpired = _prepared.selectPrepared(
      'SELECT 1 FROM events WHERE expiration IS NOT NULL '
      'AND expiration < ? LIMIT 1',
      [now],
    );
    if (anyExpired.isEmpty) return 0;
    _prepared.executePrepared(
      'DELETE FROM event_tags WHERE event_id IN (SELECT id FROM events '
      'WHERE expiration IS NOT NULL AND expiration < ?)',
      [now],
    );
    _prepared.executePrepared(
      'DELETE FROM events WHERE expiration IS NOT NULL AND expiration < ?',
      [now],
    );
    return _prepared
            .selectPrepared('SELECT changes() AS c', const [])
            .first['c']
        as int;
  }

  /// NIP-09: true when the author already asked to delete this
  /// event, by id or by coordinate with `created_at` up to the
  /// deletion request's. Tombstones record who deleted, so
  /// nobody can pre-delete someone else's events; the one
  /// exception is NIP-59, where the recipient of a gift wrap
  /// (kind 1059) may tombstone the wrap that `p`-tags them.
  bool isDeleted(Event e) {
    // Prepared: every EVENT in the handler pays this (and so
    // does save); unprepared it was ~9 µs of SQL parsing per
    // event (external bench).
    if (_prepared.deletionById.select([e.id, e.pubkey]).isNotEmpty) return true;
    // NIP-59: the recipient who deleted the 1059 wrap that
    // p-tags them leaves a tombstone in their name; if the
    // wrap comes back (the throwaway key signed it, not them)
    // it does not resurrect. Not one SELECT per p: a wrap can
    // carry ~1,800 recipients in the 128 KiB message and the
    // exact duplicate (which skips Schnorr) repeated those
    // ~1,800 selects on the main thread — 17.1 ms/op measured
    // with an external bench. Tombstones for one
    // id are normally zero or one, so they are fetched by PK
    // (cap 65) and crossed with the p tags in Dart; only if
    // someone planted more than 64 tombstones for the same id
    // are they probed in IN batches of 500, still bounded.
    if (e.kind == 1059) {
      final tombstones = _prepared.selectPrepared(
        'SELECT pubkey FROM borrados_id WHERE id = ? LIMIT 65',
        [e.id],
      );
      if (tombstones.length <= 64) {
        if (tombstones.isNotEmpty) {
          final who = {for (final f in tombstones) f['pubkey'] as String};
          for (final t in e.tags) {
            if (t.length >= 2 && t[0] == 'p' && who.contains(t[1])) {
              return true;
            }
          }
        }
      } else {
        final recipients = <String>{
          for (final t in e.tags)
            if (t.length >= 2 && t[0] == 'p') t[1],
        }.toList();
        for (final batch in sqlBatches(recipients)) {
          final found = _prepared.selectPrepared(
            'SELECT 1 FROM borrados_id WHERE id = ? '
            'AND pubkey IN (${sqlPlaceholders(batch.length)}) LIMIT 1',
            [e.id, ...batch],
          );
          if (found.isNotEmpty) return true;
        }
      }
    }
    if (e.isReplaceable || e.isAddressable) {
      final d = e.isAddressable ? e.dIdentifier : '';
      final byCoordinate = _prepared.deletionByCoordinate.select([
        e.kind,
        e.pubkey,
        d,
      ]);
      if (byCoordinate.isNotEmpty &&
          e.createdAt <= (byCoordinate.first['hasta'] as int)) {
        return true;
      }
    }
    return false;
  }

  /// Applies a kind 5 deletion request (NIP-09): deletes the
  /// referenced events and leaves tombstones so they cannot be
  /// republished. Only the author may delete their own events,
  /// with the NIP-59 exception that a gift wrap's recipient
  /// may delete the wrap `p`-tagging them. If any target
  /// belongs to someone else nothing is applied and the
  /// rejection reason is returned; null means it applied.
  String? applyDeletion(Event e) {
    final deletion = Deletion.fromEvent(e);
    // In batches, not per id: a kind 5 can carry ~1,000 ids
    // in one message (128 KiB cap) and the old path ran three
    // unprepared statements per id — 36 ms median on the main
    // thread with an external bench, repeatable
    // 20 times/s per connection. The semantics are the same:
    // first validate that no target is foreign (if one is,
    // nothing applies), then tombstones and deletion in one
    // transaction. Everything is synchronous in this isolate:
    // no other EVENT interleaves between validating and
    // deleting.
    final ids = deletion.ids.toSet().toList();
    final existing = <String, (String, int)>{};
    for (final batch in sqlBatches(ids)) {
      for (final f in _prepared.selectPrepared(
        'SELECT id, pubkey, kind FROM events '
        'WHERE id IN (${sqlPlaceholders(batch.length)})',
        batch,
      )) {
        existing[f['id'] as String] = (f['pubkey'] as String, f['kind'] as int);
      }
    }
    // Foreign targets: only 1059 gift wraps p-tagging the
    // deleter pass (NIP-59); any other foreign target rejects
    // everything.
    final foreignWraps = <String>[];
    for (final entry in existing.entries) {
      if (entry.value.$1 == e.pubkey) continue;
      if (entry.value.$2 != 1059) {
        return 'invalid: no podés borrar eventos de otro autor (NIP-09)';
      }
      foreignWraps.add(entry.key);
    }
    final wrapsForMe = <String>{};
    for (final batch in sqlBatches(foreignWraps)) {
      for (final f in _prepared.selectPrepared(
        'SELECT event_id FROM event_tags WHERE name = ? AND value = ? '
        'AND event_id IN (${sqlPlaceholders(batch.length)})',
        ['p', e.pubkey, ...batch],
      )) {
        wrapsForMe.add(f['event_id'] as String);
      }
    }
    if (wrapsForMe.length != foreignWraps.length) {
      return 'invalid: no podés borrar eventos de otro autor (NIP-09)';
    }
    for (final c in deletion.coordinates) {
      if (c.pubkey != e.pubkey) {
        return 'invalid: no podés borrar eventos de otro autor (NIP-09)';
      }
    }
    _prepared.begin.execute();
    try {
      for (final batch in sqlBatches(ids)) {
        _prepared.executePrepared(
          'INSERT OR IGNORE INTO borrados_id (id, pubkey) VALUES '
          '${List.filled(batch.length, '(?, ?)').join(', ')}',
          [
            for (final id in batch) ...[id, e.pubkey],
          ],
        );
      }
      // Own events and wraps for me, decided before deleting:
      // if the tags went first, the p that allows deleting
      // the wrap would no longer be there.
      final toDelete = <String>{
        for (final entry in existing.entries)
          if (entry.value.$1 == e.pubkey || wrapsForMe.contains(entry.key))
            entry.key,
      };
      for (final batch in sqlBatches(deletion.coordinates)) {
        _prepared.executePrepared(
          'INSERT INTO borrados_coord (kind, pubkey, d, hasta) VALUES '
          '${List.filled(batch.length, '(?, ?, ?, ?)').join(', ')} '
          'ON CONFLICT(kind, pubkey, d) DO UPDATE SET '
          'hasta = MAX(hasta, excluded.hasta) '
          // Without the WHERE, re-applying the same duplicate
          // kind 5 rewrote every tombstone even when `hasta`
          // had not changed.
          'WHERE excluded.hasta > borrados_coord.hasta',
          [
            for (final c in batch) ...[
              c.kind,
              c.pubkey,
              c.normalizedD,
              e.createdAt,
            ],
          ],
        );
      }
      toDelete.addAll(_idsByCoordinates(deletion.coordinates, e.createdAt));
      deleteEvents(toDelete.toList());
      _prepared.commit.execute();
    } catch (_) {
      _prepared.rollback.execute();
      rethrow;
    }
    return null;
  }

  /// Ids removed by the `a` coordinates of a kind 5, with
  /// `created_at <= until`. Grouped, not one query per
  /// coordinate: 1,200 distinct coordinates from the same
  /// author paid 1,200 unprepared SELECTs on the main thread
  /// (25.5 ms per duplicate OK, an external bench;
  /// grouped it drops to 9.6 ms, the same as the repeats that
  /// deletion.dart deduplicates). Replaceables: one query per
  /// (kind, pubkey), the `d` does not identify them.
  /// Addressables: one per (kind, pubkey) plus batches of 500
  /// `d` values through the tag index, confirming each
  /// candidate's first `d` as in [coordinateCandidates] (a
  /// matching second `d` does not identify the event); the
  /// empty `d` also adds events with no `d` tag, once per
  /// group. Coordinates of kinds that are neither replaceable
  /// nor addressable delete nothing, as before (the tombstone
  /// is still left: the caller writes it for all of them).
  Set<String> _idsByCoordinates(List<Coordinate> coordinates, int until) {
    final ids = <String>{};
    final replaceables = <(int, String)>{};
    final addressables = <(int, String), Set<String>>{};
    for (final c in coordinates) {
      if (c.isReplaceable) {
        replaceables.add((c.kind, c.pubkey));
      } else if (c.isAddressable) {
        addressables.putIfAbsent((c.kind, c.pubkey), () => {}).add(c.d);
      }
    }
    for (final (kind, pubkey) in replaceables) {
      for (final f in coordinateCandidates(pubkey, kind, until: until)) {
        ids.add(f['id'] as String);
      }
    }
    for (final entry in addressables.entries) {
      final (kind, pubkey) = entry.key;
      final dValues = entry.value;
      for (final batch in sqlBatches(dValues.toList())) {
        final rows = _prepared.selectPrepared(
          'SELECT e.id, e.tags FROM events e '
          'JOIN event_tags t ON t.event_id = e.id '
          "AND t.name = 'd' AND t.value IN (${sqlPlaceholders(batch.length)}) "
          'WHERE e.pubkey = ? AND e.kind = ? AND e.created_at <= ?',
          [...batch, pubkey, kind, until],
        );
        for (final f in rows) {
          if (dValues.contains(
            dIdentifierFromStoredTags(f['tags'] as String),
          )) {
            ids.add(f['id'] as String);
          }
        }
      }
      if (dValues.contains('')) {
        final rows = _prepared.selectPrepared(
          'SELECT e.id FROM events e '
          'WHERE e.pubkey = ? AND e.kind = ? AND e.created_at <= ? '
          'AND NOT EXISTS (SELECT 1 FROM event_tags t '
          "WHERE t.event_id = e.id AND t.name = 'd')",
          [pubkey, kind, until],
        );
        for (final f in rows) {
          ids.add(f['id'] as String);
        }
      }
    }
    return ids;
  }

  /// NIP-62: deletes everything by the author up to [until],
  /// plus the gift wraps (kind 1059) that `p`-tag them, in one
  /// transaction. Returns how many events were removed.
  int applyVanish(String pubkey, int until) {
    final ids = _prepared.selectPrepared(
      'SELECT id FROM events WHERE pubkey = ? AND created_at <= ? '
      'UNION SELECT e.id FROM events e JOIN event_tags t '
      'ON t.event_id = e.id WHERE e.kind = 1059 AND t.name = ? '
      'AND t.value = ? AND e.created_at <= ?',
      [pubkey, until, 'p', pubkey, until],
    );
    // In batches and one transaction: two unprepared DELETEs
    // with autocommit per event made vanishing an author with
    // a long history a long main-thread stall.
    _prepared.begin.execute();
    try {
      deleteEvents([for (final f in ids) f['id'] as String]);
      _prepared.commit.execute();
    } catch (_) {
      _prepared.rollback.execute();
      rethrow;
    }
    return ids.length;
  }
}
