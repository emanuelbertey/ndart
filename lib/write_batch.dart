/// Group commit for event writes: validated events collect
/// for one fixed frame and commit in a single SQLite
/// transaction, instead of one transaction per event.
///
/// The rhythm is fixed, not adaptive: every [frameMs]
/// milliseconds whatever collected is stored, and reaching
/// [maxBatch] events stores at once without waiting for
/// the frame. The defaults (25 ms, 1,000) cap the added
/// OK latency at 25 ms and the write rate at
/// 40,000 events/s in fixed rhythm; a lone event still
/// waits one frame, which is the price of the rhythm and
/// stays under any client timeout. [frameMs] 0 (or
/// [maxBatch] 1) restores one transaction per event.
///
/// Callbacks run after the commit, in arrival order, so an
/// OK or a broadcast never announces an event a crash
/// could still lose. Readers are not involved: WAL lets
/// the read-only worker connections keep reading the last
/// committed snapshot while the batch commits
/// (sqlite_pragmas.dart).
library;

import 'dart:async';

import 'event.dart';
import 'sqlite_store.dart';

/// Collects validated events and stores them per frame;
/// see the library doc for the rhythm and the guarantees.
class WriteBatch {
  /// Creates the batch over [store] with the frame and
  /// size cap from relay.toml (`[database] write_frame_ms`
  /// / `write_batch_max`).
  WriteBatch(this._store, {required this.frameMs, required this.maxBatch});

  final SqliteStore _store;

  /// Frame length in milliseconds; 0 stores immediately.
  final int frameMs;

  /// Events per batch at most; reaching it flushes at once.
  final int maxBatch;

  final _pending = <(Event, void Function(bool stored, Object? error))>[];
  Timer? _frame;

  /// Events collected and not yet committed.
  int get pending => _pending.length;

  /// Queues [event] for the next frame; [done] runs after
  /// the commit with whether it was stored, or the SQL
  /// error that dropped only this event. When the whole
  /// transaction fails every queued [done] gets the error
  /// and nothing was stored.
  void add(Event event, void Function(bool stored, Object? error) done) {
    _pending.add((event, done));
    if (frameMs <= 0 || _pending.length >= maxBatch) {
      flush();
    } else {
      _frame ??= Timer(Duration(milliseconds: frameMs), flush);
    }
  }

  /// Commits whatever is collected right now, in arrival
  /// order. Called by the frame, by the size cap, and
  /// before operations that must see every earlier event
  /// stored (deletions, vanish, group moderation).
  void flush() {
    _frame?.cancel();
    _frame = null;
    if (_pending.isEmpty) return;
    final batch = List.of(_pending);
    _pending.clear();
    final ({List<bool> stored, List<Object?> errors}) result;
    try {
      result = _store.saveBatch([for (final (event, _) in batch) event]);
    } catch (error) {
      for (final (_, done) in batch) {
        done(false, error);
      }
      return;
    }
    for (var i = 0; i < batch.length; i++) {
      batch[i].$2(result.stored[i], result.errors[i]);
    }
  }
}
