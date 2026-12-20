/// Speed PRAGMAs applied when opening SQLite (official docs at
/// sqlite.org).
library;

import 'package:sqlite3/sqlite3.dart';

import 'relay_config.dart';

/// Applies the relay's speed PRAGMAs to the open database [db]:
/// WAL journaling with `synchronous=NORMAL` (in WAL mode NORMAL
/// syncs at checkpoint instead of on every commit; a power cut
/// can lose the last transactions but does not corrupt the
/// database), a 5 second `busy_timeout` so writers wait for the
/// lock instead of failing with SQLITE_BUSY at once, and a page
/// `cache_size` taken from the `[cache]` sqlite_mb budget in
/// relay.toml (see relay_config.dart), given as negative KiB so
/// the page cache has the ceiling the operator set instead of
/// SQLite's default of about 2 MiB. At 50k rows no speedup was
/// measured (external bench; the database fits in the
/// OS cache) — the point is the operator's ceiling, not speed
/// on a small database.
///
/// When [config] is omitted, the current relay configuration
/// (`RelayConfig.current`) supplies the cache budget.
///
/// Tried and NOT applied: mmap_size=256MiB and
/// temp_store=MEMORY (no measurable improvement at 50k rows).
void applySpeedPragmas(Database db, [RelayConfig? config]) {
  final cfg = config ?? RelayConfig.current;
  final cacheKiB = cfg.sqliteCacheKiB;
  db.execute('''
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    PRAGMA busy_timeout = 5000;
    PRAGMA cache_size = -$cacheKiB;
  ''');
  // Checkpoint deferral (relay_config.dart
  // walCheckpointMb, wal_checkpoint.dart): the default
  // 1,000-page autocheckpoint fires inside the writer's
  // COMMIT on almost every batch. Raise it to the
  // configured WAL size so it is only a fallback; the
  // background checkpointer normally beats it. 0 keeps
  // SQLite's default.
  if (cfg.walCheckpointMb > 0) {
    final pageSize = db.select('PRAGMA page_size').first.values.first as int;
    final pages = cfg.walCheckpointMb * 1024 * 1024 ~/ pageSize;
    db.execute('PRAGMA wal_autocheckpoint = $pages');
  }
}
