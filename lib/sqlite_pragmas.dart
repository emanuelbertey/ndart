/// PRAGMAs de velocidad al abrir SQLite (docu oficial sqlite.org).
library;

import 'package:sqlite3/sqlite3.dart';

import 'config_relay.dart';

/// WAL + synchronous=NORMAL: en WAL, NORMAL sincroniza en
/// checkpoint y no en cada commit; un corte de luz puede perder
/// las últimas transacciones pero no corrompe la base
/// (sqlite.org/pragma.html#pragma_synchronous, wal.html).
/// busy_timeout: esperar el lock en vez de SQLITE_BUSY inmediato.
///
/// cache_size sale de [cache] sqlite_mb en relay.toml
/// (config_relay.dart), en KiB negativos: su propio
/// presupuesto MB, como cada cache. A 50k filas no se midió
/// mejora (banco/bench_cache.dart, la base entra en cache del
/// SO); el punto no es velocidad a base chica sino que el
/// cache de páginas tenga el techo que el operador le dio en
/// vez del defecto de SQLite (~2 MiB).
///
/// Probados y NO aplicados: mmap_size=256MiB,
/// temp_store=MEMORY (sin mejora medible a 50k filas).
void aplicarPragmasVelocidad(Database db, [ConfigRelay? config]) {
  final cacheKiB = (config ?? ConfigRelay.actual).sqliteCacheKiB;
  db.execute('''
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    PRAGMA busy_timeout = 5000;
    PRAGMA cache_size = -$cacheKiB;
  ''');
}
