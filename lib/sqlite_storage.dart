/// Storing events: duplicates, tombstones and replacement by
/// coordinate (replaceable/addressable events, NIP-01), in a
/// single transaction per event ([SqliteStorage.save]) or
/// one transaction per write batch
/// ([SqliteStorage.saveBatch], write_batch.dart).
library;

import 'package:sqlite3/sqlite3.dart';

import 'sqlite_deletions.dart';
import 'event.dart';
import 'event_row.dart';
import 'expiration.dart';
import 'sqlite_prepared.dart';

/// Stores events in SQLite applying the NIP-01 rules
/// (duplicate, replaceable and addressable), the deletion
/// tombstones and NIP-40 expiration.
class SqliteStorage {
  /// Creates the store on the open database, with its
  /// prepared statements and the deletion checks.
  SqliteStorage(this._db, this._prepared, this._deletions);

  // The prepared statements use the database; it is kept here
  // for future store queries without changing the constructor.
  // ignore: unused_field
  final Database _db;
  final PreparedStatements _prepared;
  final SqliteDeletions _deletions;

  /// Stores [e] and returns true when it was stored. Returns
  /// false when it already existed, was deleted (tombstone),
  /// had expired (NIP-40), or lost to a newer event at the
  /// same replaceable/addressable coordinate (NIP-01); when
  /// it wins, the older events at that coordinate are removed
  /// in the same transaction. On ties the smaller id wins.
  bool save(Event e) {
    final expiration = Expiration.fromEvent(e);
    if (expiration.expired) return false; // NIP-40
    // Duplicates and deletions are dropped without opening a
    // write transaction: re-publishing what is already stored
    // is the common case between relays and writes nothing.
    // save is synchronous on the main thread, so no other
    // EVENT interleaves between the check and the BEGIN; the
    // existence check repeats inside in case another process
    // wrote to the same database in between.
    if (_prepared.exists.select([e.id]).isNotEmpty) return false;
    if (_deletions.isDeleted(e)) return false;
    _prepared.begin.execute();
    try {
      final stored = _saveInTransaction(e, expiration);
      _prepared.commit.execute();
      if (stored) _deletions.noteStoredExpiration(expiration.timestamp);
      return stored;
    } catch (_) {
      _prepared.rollback.execute();
      rethrow;
    }
  }

  /// Stores [events] in ONE transaction (the write batch,
  /// write_batch.dart), in list order, returning per event
  /// whether it was stored, with the same rules as [save]:
  /// duplicates inside the batch see the earlier copy,
  /// replaceable/addressable coordinates resolve in order,
  /// tombstones and expiration drop their event. Each event
  /// runs under a savepoint, so one event failing at the
  /// SQL level is reported in [errors] (same index) and
  /// rolled back alone; the rest still commit. A failure
  /// of the transaction itself (BEGIN/COMMIT) throws and
  /// nothing is stored.
  ({List<bool> stored, List<Object?> errors}) saveBatch(List<Event> events) {
    final stored = List<bool>.filled(events.length, false);
    final errors = List<Object?>.filled(events.length, null);
    final expirations = <int?>[];
    // Tag rows of the whole batch go in as a few multi-row
    // INSERTs after the event rows (sqlite_prepared.dart);
    // events a later coordinate winner deletes are skipped
    // there, as if inserted and deleted.
    final storedEvents =
        <({String id, int createdAt, List<List<String>> tags})>[];
    final deletedIds = <String>{};
    _prepared.begin.execute();
    try {
      for (var i = 0; i < events.length; i++) {
        final e = events[i];
        final expiration = Expiration.fromEvent(e);
        _prepared.savepoint.execute();
        try {
          stored[i] =
              !expiration.expired &&
              _saveInTransaction(
                e,
                expiration,
                deferTags: true,
                deletedIds: deletedIds,
              );
          if (stored[i]) {
            storedEvents.add((id: e.id, createdAt: e.createdAt, tags: e.tags));
          }
          _prepared.releaseSavepoint.execute();
        } catch (error) {
          _prepared.rollbackSavepoint.execute();
          _prepared.releaseSavepoint.execute();
          errors[i] = error;
        }
        expirations.add(stored[i] ? expiration.timestamp : null);
      }
      _prepared.indexTagsBatch(storedEvents, deletedIds);
      _prepared.commit.execute();
    } catch (_) {
      _prepared.rollback.execute();
      rethrow;
    }
    // So the per-query purge can skip its probe until
    // these events are actually due (sqlite_deletions.dart).
    for (final timestamp in expirations) {
      _deletions.noteStoredExpiration(timestamp);
    }
    return (stored: stored, errors: errors);
  }

  /// The insert itself, inside the caller's transaction:
  /// duplicate and tombstone checks repeat here so a batch
  /// (or another process) writing the same id first is
  /// seen, coordinate losers are deleted, then the row and
  /// its tag index go in.
  bool _saveInTransaction(
    Event e,
    Expiration expiration, {
    bool deferTags = false,
    Set<String>? deletedIds,
  }) {
    if (_prepared.exists.select([e.id]).isNotEmpty) return false;
    if (_deletions.isDeleted(e)) return false;
    if (e.isReplaceable || e.isAddressable) {
      final rows = _deletions.coordinateCandidates(
        e.pubkey,
        e.kind,
        d: e.isAddressable ? e.dIdentifier : null,
      );
      for (final f in rows) {
        if (e.isAddressable &&
            dIdentifierFromStoredTags(f['tags'] as String) != e.dIdentifier) {
          continue;
        }
        final otherId = f['id'] as String;
        final otherCreatedAt = f['created_at'] as int;
        final otherWins =
            otherCreatedAt > e.createdAt ||
            (otherCreatedAt == e.createdAt && otherId.compareTo(e.id) < 0);
        if (otherWins) return false;
        _prepared.deleteEvent(otherId);
        deletedIds?.add(otherId);
      }
    }
    final tagsJson = e.tagsJson();
    _prepared.insert.execute([
      e.id,
      e.pubkey,
      e.createdAt,
      e.kind,
      tagsJson,
      e.content,
      e.sig,
      expiration.timestamp,
      // Repeated for the raw expression, only when
      // [database] raw = true (sqlite_prepared.dart).
      if (_prepared.config.databaseRaw) ...[
        e.id,
        e.pubkey,
        e.createdAt,
        e.kind,
        tagsJson,
        e.content,
        e.sig,
      ],
    ]);
    if (!deferTags) _prepared.indexTags(e.id, e.createdAt, e.tags);
    return true;
  }
}
