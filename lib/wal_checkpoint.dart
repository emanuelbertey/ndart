/// Background WAL checkpointing for the event store.
///
/// Why: with SQLite's default `wal_autocheckpoint` (1,000
/// pages), a write batch that dirties more than that --
/// a few hundred events with random ids touching the
/// table and every index -- checkpoints inside its own
/// COMMIT: the writer copies the WAL back into the
/// database file and fsyncs, on the main isolate, before
/// any OK goes out. Measured 2026-12-20 on the 100k
/// Magnitude dataset, disk-backed: commit was 97% of
/// store time and ingest sat at ~225-276/s, while the
/// same ingest on tmpfs ran 3,414/s. Deferring the
/// checkpoint (autocheckpoint threshold raised, see
/// sqlite_pragmas.dart) lets dirty pages coalesce in
/// the WAL -- a page dirtied by ten batches is copied
/// back once -- and running it here, in its own isolate
/// on its own connection, keeps the copy and the fsync
/// off the writer entirely.
///
/// Durability is unchanged: `synchronous=NORMAL` in WAL
/// mode already only syncs at checkpoint, so a power cut
/// can lose the transactions still only in the WAL but
/// cannot corrupt the database. A larger WAL just makes
/// that window (and crash recovery replay) bigger; the
/// threshold is operator-configurable
/// (`[database] wal_checkpoint_mb`).
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

/// Owns the checkpoint isolate for one database file.
/// Start it once the store is open ([SqliteStore] does
/// this from `startWalCheckpointer`, called by the relay
/// binary); [stop] kills it. An encrypted database never
/// gets one: the passphrase is deliberately not copied
/// into another isolate, so its checkpoints stay on the
/// writer at the raised autocheckpoint threshold.
class WalCheckpointer {
  WalCheckpointer._(this._isolate);

  final Isolate _isolate;

  /// Spawns the checkpoint isolate for the database at
  /// [path], checkpointing (PASSIVE, so readers and the
  /// writer keep going) whenever the `-wal` file passes
  /// [thresholdBytes].
  static Future<WalCheckpointer> start(String path, int thresholdBytes) async {
    final isolate = await Isolate.spawn(
      _checkpointLoop,
      (path, thresholdBytes),
      debugName: 'ndart-wal-checkpoint',
      errorsAreFatal: false,
    );
    return WalCheckpointer._(isolate);
  }

  /// Kills the isolate. A checkpoint in flight may be cut
  /// short; that is safe (the WAL keeps whatever was not
  /// copied yet) and the store's close checkpoints the
  /// rest before closing the file.
  void stop() => _isolate.kill(priority: Isolate.immediate);
}

void _checkpointLoop((String, int) args) {
  final (path, thresholdBytes) = args;
  final wal = File('$path-wal');
  Database? db;
  Timer.periodic(const Duration(milliseconds: 200), (_) {
    try {
      if (!wal.existsSync() || wal.lengthSync() < thresholdBytes) {
        return;
      }
      db ??= sqlite3.open(path)..execute('PRAGMA busy_timeout = 5000;');
      // PASSIVE copies what it can without blocking the
      // writer or readers; repeat while it makes progress
      // and the WAL is still over the threshold. A busy
      // result (a reader holding an old snapshot) just
      // retries on the next tick.
      for (var i = 0; i < 16; i++) {
        final row = db!.select('PRAGMA wal_checkpoint(PASSIVE)').first;
        final busy = row.values[0] as int;
        final logPages = row.values[1] as int;
        final donePages = row.values[2] as int;
        if (busy != 0 || donePages >= logPages) break;
        if (!wal.existsSync() || wal.lengthSync() < thresholdBytes) {
          break;
        }
      }
    } catch (_) {
      // The database may be closing or the file moving;
      // checkpointing is an optimization, never a reason
      // to take the relay down. Next tick retries.
      try {
        db?.close();
      } catch (_) {}
      db = null;
    }
  });
}
