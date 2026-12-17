/// PRAGMAs de velocidad al abrir SQLite (docu oficial sqlite.org).
///
/// Speed PRAGMAs applied when opening SQLite (official docs at
/// sqlite.org).
library;

import 'package:sqlite3/sqlite3.dart';

import 'relay_config.dart';

/// WAL + synchronous=NORMAL: en WAL, NORMAL sincroniza en
/// checkpoint y no en cada commit; un corte de luz puede perder
/// las últimas transacciones pero no corrompe la base
/// (sqlite.org/pragma.html#pragma_synchronous, wal.html).
/// busy_timeout: esperar el lock en vez de SQLITE_BUSY inmediato.
///
/// cache_size sale de [cache] sqlite_mb en relay.toml
/// (relay_config.dart), en KiB negativos: su propio
/// presupuesto MB, como cada cache. A 50k filas no se midió
/// mejora (banco/bench_cache.dart, la base entra en cache del
/// SO); el punto no es velocidad a base chica sino que el
/// cache de páginas tenga el techo que el operador le dio en
/// vez del defecto de SQLite (~2 MiB).
///
/// Probados y NO aplicados: mmap_size=256MiB,
/// temp_store=MEMORY (sin mejora medible a 50k filas).
///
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
/// measured (banco/bench_cache.dart; the database fits in the
/// OS cache) — the point is the operator's ceiling, not speed
/// on a small database.
///
/// When [config] is omitted, the current relay configuration
/// (`RelayConfig.current`) supplies the cache budget.
///
/// Tried and NOT applied: mmap_size=256MiB and
/// temp_store=MEMORY (no measurable improvement at 50k rows).
void aplicarPragmasVelocidad(Database db, [RelayConfig? config]) {
  final cacheKiB = (config ?? RelayConfig.current).sqliteCacheKiB;
  db.execute('''
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    PRAGMA busy_timeout = 5000;
    PRAGMA cache_size = -$cacheKiB;
  ''');
}
