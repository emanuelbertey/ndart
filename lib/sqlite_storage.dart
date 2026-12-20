/// Storing events: duplicates, tombstones and replacement by
/// coordinate (replaceable/addressable events, NIP-01), all
/// in a single transaction.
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
    // A single transaction: one commit per event (before, each
    // statement autocommitted with its own fsync) and atomic
    // if anything fails.
    _prepared.begin.execute();
    try {
      if (_prepared.exists.select([e.id]).isNotEmpty) {
        _prepared.commit.execute();
        return false;
      }
      if (e.isReplaceable || e.isAddressable) {
        final rows = _deletions.coordinateCandidates(e.pubkey, e.kind,
            d: e.isAddressable ? e.dIdentifier : null);
        for (final f in rows) {
          if (e.isAddressable &&
              dIdentifierFromStoredTags(f['tags'] as String) != e.dIdentifier) {
            continue;
          }
          final otherId = f['id'] as String;
          final otherCreatedAt = f['created_at'] as int;
          final otherWins = otherCreatedAt > e.createdAt ||
              (otherCreatedAt == e.createdAt && otherId.compareTo(e.id) < 0);
          if (otherWins) {
            _prepared.commit.execute();
            return false;
          }
          _prepared.deleteEvent(otherId);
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
      _prepared.indexTags(e.id, e.createdAt, e.tags);
      _prepared.commit.execute();
      // So the per-query purge can skip its probe until
      // this event is actually due (sqlite_deletions.dart).
      _deletions.noteStoredExpiration(expiration.timestamp);
      return true;
    } catch (_) {
      _prepared.rollback.execute();
      rethrow;
    }
  }
}
