/// Esquema y migraciones de la base del relay: tablas de
/// eventos/tags/tumbas, expiración NIP-40, índice de tags y
/// FTS5 de búsqueda NIP-50.
///
/// Relay database schema and migrations: event/tag/tombstone
/// tables, NIP-40 expiration, the tag index and the NIP-50
/// FTS5 search index.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'expiracion.dart';
import 'fila_evento.dart';
import 'sqlite_preparadas.dart';

/// Tablas e índices base, si la base es nueva.
///
/// Creates the base tables and indexes if the database is new:
/// `events`, the denormalized `event_tags` index table (with
/// its date-ordered `(name, value, created_at, event_id)`
/// index, so a tag walk can stop at the REQ limit) and the
/// `borrados_id` / `borrados_coord` tombstone tables. On an
/// older database it also adds the missing
/// `event_tags.created_at` column before that index is built;
/// backfilling old rows is [EsquemaSqlite.migrarTagsFecha].
void crearTablasEventos(Database db) {
  db.execute('''
  CREATE TABLE IF NOT EXISTS events (
    id TEXT PRIMARY KEY,
    pubkey TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    kind INTEGER NOT NULL,
    tags TEXT NOT NULL,
    content TEXT NOT NULL,
    sig TEXT NOT NULL,
    expiration INTEGER
  );
  CREATE INDEX IF NOT EXISTS idx_events_pubkey_created
    ON events(pubkey, created_at DESC, id ASC);
  CREATE INDEX IF NOT EXISTS idx_events_kind_created
    ON events(kind, created_at DESC, id ASC);
  CREATE INDEX IF NOT EXISTS idx_events_created
    ON events(created_at DESC, id ASC);
  CREATE TABLE IF NOT EXISTS event_tags (
    event_id TEXT NOT NULL,
    name TEXT NOT NULL,
    value TEXT NOT NULL,
    created_at INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (event_id, name, value)
  );
  CREATE TABLE IF NOT EXISTS borrados_id (
    id TEXT NOT NULL,
    pubkey TEXT NOT NULL,
    PRIMARY KEY (id, pubkey)
  );
  CREATE TABLE IF NOT EXISTS borrados_coord (
    kind INTEGER NOT NULL,
    pubkey TEXT NOT NULL,
    d TEXT NOT NULL,
    hasta INTEGER NOT NULL,
    PRIMARY KEY (kind, pubkey, d)
  );
''');
  // event_tags.created_at denormalizado (fecha del evento): el
  // índice (name, value, created_at DESC, event_id) deja caminar
  // un tag ya ordenado por fecha y cortar en el LIMIT del REQ.
  // Sin él, la condición `id IN (SELECT ...)` materializaba
  // todos los ids del tag y ordenaba antes del LIMIT: un #t con
  // 30.000 coincidencias y limit=50 tardaba 160-324 ms por
  // WebSocket (banco/bench_tag_comun.py), y el EXISTS inverso
  // escaneaba toda la tabla para un tag raro (57 ms de SQL con
  // 60.000 eventos contra 0,04 entrando por el índice). El
  // índice nuevo cubre también los usos viejos por (name, value)
  // — COUNT, borrados, portones — así que el viejo se descarta.
  // En una base vieja la tabla ya existe sin la columna: se
  // agrega acá (antes de migrarTags, que indexa con fecha) y el
  // backfill de las filas viejas es migrarTagsFecha.
  final columnas = db.select('PRAGMA table_info(event_tags)');
  if (!columnas.any((f) => f['name'] == 'created_at')) {
    db.execute('ALTER TABLE event_tags '
        'ADD COLUMN created_at INTEGER NOT NULL DEFAULT 0');
  }
  db.execute('CREATE INDEX IF NOT EXISTS '
      'idx_event_tags_name_value_created '
      'ON event_tags(name, value, created_at DESC, event_id)');
  db.execute('DROP INDEX IF EXISTS idx_event_tags_name_value');
}

/// One-time migrations for databases created by older versions,
/// each gated by `PRAGMA user_version` so reopening an already
/// migrated database does not rescan it. Run once at startup,
/// after [crearTablasEventos].
class EsquemaSqlite {
  /// Wraps the open database, its prepared statements and the
  /// expired-event purge callback (called by [migrarExpiracion]
  /// on every open, entering through the expiration index).
  EsquemaSqlite(this._db, this._preparadas, this._purgarExpirados);

  final Database _db;
  final SentenciasPreparadas _preparadas;
  final int Function([int?]) _purgarExpirados;

  /// Índice de texto FTS5 con trigramas para `search` NIP-50
  /// (consulta_sql.dart): sin él cada búsqueda escaneaba toda la
  /// tabla con `lower(content) LIKE` en el hilo principal —
  /// medido con banco/bench_busqueda.py (60.000 kind 1, usuario
  /// Python por WS): término raro o inexistente ~42 ms de
  /// mediana bloqueando a todos, y el rate limit de 20/s por
  /// conexión no lo acota porque alcanza una conexión
  /// repitiendo el REQ. El trigram indexa subcadenas (la
  /// semántica actual: `mate` matchea dentro de otra palabra,
  /// con puntuación y acentos literales) y el LIKE queda como
  /// verificación exacta sobre los candidatos. Contenido
  /// externo (`content='events'`): el texto no se duplica, los
  /// triggers mantienen el índice en cada insert/delete/update
  /// de contenido — también en los borrados NIP-09/40/62 y
  /// reemplazables, que pasan por DELETE — y una base vieja se
  /// indexa una vez con `rebuild` al abrir. El costo es al
  /// guardar: indexar trigramas suma trabajo por evento nuevo
  /// (banco/bench_guardar.dart), a cambio de que buscar deje de
  /// ser lineal en el tamaño de la base.
  ///
  /// Creates the FTS5 trigram full-text index used by NIP-50
  /// `search` (see consulta_sql.dart), with external content
  /// (`content='events'`, so text is not duplicated) and
  /// insert/delete/update triggers keeping it in sync —
  /// including NIP-09/40/62 deletions, which go through
  /// DELETE. An older database is indexed once with `rebuild`
  /// when the table first appears.
  void migrarBusqueda() {
    final existe = _db
        .select("SELECT 1 FROM sqlite_master WHERE name = 'events_fts'")
        .isNotEmpty;
    _db.execute('''
      CREATE VIRTUAL TABLE IF NOT EXISTS events_fts USING fts5(
        content, content='events', content_rowid='rowid',
        tokenize='trigram');
      CREATE TRIGGER IF NOT EXISTS events_fts_ai
        AFTER INSERT ON events BEGIN
          INSERT INTO events_fts(rowid, content)
            VALUES (new.rowid, new.content);
        END;
      CREATE TRIGGER IF NOT EXISTS events_fts_ad
        AFTER DELETE ON events BEGIN
          INSERT INTO events_fts(events_fts, rowid, content)
            VALUES ('delete', old.rowid, old.content);
        END;
      CREATE TRIGGER IF NOT EXISTS events_fts_au
        AFTER UPDATE OF content ON events BEGIN
          INSERT INTO events_fts(events_fts, rowid, content)
            VALUES ('delete', old.rowid, old.content);
          INSERT INTO events_fts(rowid, content)
            VALUES (new.rowid, new.content);
        END;
    ''');
    if (!existe) {
      _db.execute("INSERT INTO events_fts(events_fts) VALUES ('rebuild')");
    }
  }

  /// NIP-40 en bases viejas: columna `expiration` + backfill desde
  /// los tags ya guardados, e índice para purgar por SQL.
  ///
  /// El backfill es migración única (`user_version` 2, después
  /// del 1 de [migrarTags]): corría en cada apertura y el
  /// `expiration IS NULL AND tags LIKE ...` escaneaba la tabla
  /// entera — casi toda fila no expira y queda en NULL para
  /// siempre — así que reabrir crecía linealmente con la
  /// historia (medido con banco/bench_apertura.dart, 100.000
  /// kind 1 sembrados: mediana 75,3 ms por reapertura). Lo que
  /// entra por `guardar` ya trae la columna poblada desde el
  /// tag, así que tras el backfill no hay nada que re-escanear;
  /// si el proceso muere a mitad del backfill, `user_version`
  /// todavía no subió y la próxima apertura lo repite. La purga
  /// de vencidos sí corre siempre: entra por el índice.
  ///
  /// Adds the NIP-40 `expiration` column to older databases,
  /// backfills it once from the stored tags (`user_version` 2,
  /// after the 1 from [migrarTags]), builds the purge index,
  /// and always purges already-expired events. If the process
  /// dies mid-backfill the version has not risen yet, so the
  /// next open repeats it.
  void migrarExpiracion() {
    final columnas = _db.select('PRAGMA table_info(events)');
    if (!columnas.any((f) => f['name'] == 'expiration')) {
      _db.execute('ALTER TABLE events ADD COLUMN expiration INTEGER');
    }
    _db.execute('CREATE INDEX IF NOT EXISTS idx_events_expiration '
        'ON events(expiration)');
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version < 2) {
      final filas = _db.select("SELECT * FROM events WHERE expiration IS NULL "
          "AND tags LIKE '%\"expiration\"%'");
      for (final f in filas) {
        final ts = Expiracion.desdeEvento(eventoDesdeFila(f)).timestamp;
        if (ts != null) {
          _db.execute(
              'UPDATE events SET expiration = ? WHERE id = ?', [ts, f['id']]);
        }
      }
      _db.execute('PRAGMA user_version = 2');
    }
    _purgarExpirados();
  }

  /// Bases viejas: índices simples reemplazados por compuestos y
  /// backfill de `event_tags` desde el JSON de tags, una sola vez
  /// (PRAGMA user_version). Solo tags de una letra: son los que
  /// un filtro `#x` puede pedir.
  ///
  /// On older databases, drops the old single-column indexes
  /// (replaced by composite ones) and backfills `event_tags`
  /// from the stored tag JSON, once (`user_version` 1). Only
  /// single-letter tags are indexed: those are the ones a
  /// `#x` filter can ask for. Runs in a transaction; on error
  /// it rolls back and rethrows.
  void migrarTags() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 1) return;
    _db.execute('DROP INDEX IF EXISTS idx_events_pubkey');
    _db.execute('DROP INDEX IF EXISTS idx_events_kind');
    final filas = _db.select('SELECT id, created_at, tags FROM events');
    _preparadas.begin.execute();
    try {
      for (final f in filas) {
        _preparadas.indexarTags(f['id'] as String, f['created_at'] as int, [
          for (final t in jsonDecode(f['tags'] as String) as List)
            [for (final v in t as List) v.toString()],
        ]);
      }
      _db.execute('PRAGMA user_version = 1');
      _preparadas.commit.execute();
    } catch (_) {
      _preparadas.rollback.execute();
      rethrow;
    }
  }

  /// Backfill de `event_tags.created_at` en bases anteriores a
  /// la columna (ver crearTablasEventos), una sola vez
  /// (`user_version` 3, después del 2 de [migrarExpiracion]: si
  /// corriera antes y subiera la versión, taparía ese backfill).
  /// Solo filas en 0: las que ya traen fecha entraron por
  /// `guardar`/`migrarTags` con la suya, y un evento con
  /// created_at 0 queda en 0, que es su fecha. Si el proceso
  /// muere a mitad, la versión no subió y se repite al abrir.
  ///
  /// Backfills `event_tags.created_at` on databases from
  /// before that column existed (see [crearTablasEventos]),
  /// once (`user_version` 3, after the 2 from
  /// [migrarExpiracion] so it cannot mask that backfill).
  /// Only rows still at 0 are touched; if the process dies
  /// mid-way the version has not risen and it repeats on the
  /// next open.
  void migrarTagsFecha() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 3) return;
    _db.execute('UPDATE event_tags SET created_at = e.created_at '
        'FROM events e WHERE e.id = event_tags.event_id '
        'AND event_tags.created_at = 0');
    _db.execute('PRAGMA user_version = 3');
  }

  /// Índices compuestos con `expiration` como última columna,
  /// una sola vez (`user_version` 4, después del 3 de
  /// [migrarTagsFecha] y con la columna ya creada por
  /// [migrarExpiracion]). La condición NIP-40 va en el WHERE
  /// de cada consulta (consulta_sql.dart) para poder purgar
  /// por tandas sin servir vencidos; sin `expiration` en el
  /// índice, la caminata por kind/autor/fecha dejaba de ser
  /// covering y cada candidata pagaba una búsqueda de fila:
  /// contar 60.000 kind 1 pasaba de 4,4 a 34,6 ms de SQL
  /// (banco/sonda_expiracion_where.dart). Recrearlos cuesta
  /// una pasada por índice al abrir una base vieja, una vez;
  /// en una base nueva están vacíos. No van en
  /// [crearTablasEventos]: una base anterior a la columna
  /// `expiration` todavía no la tiene cuando esa función
  /// corre, y crear el índice ahí fallaría.
  ///
  /// Composite indexes with `expiration` as last column, once
  /// (`user_version` 4). The NIP-40 condition sits in every
  /// query's WHERE so the purge can run in bounded batches;
  /// carrying `expiration` in the indexes keeps the
  /// kind/author/date walks covering instead of paying a row
  /// lookup per candidate.
  void migrarIndicesExpiracion() {
    final version = _db.select('PRAGMA user_version').first.values.first as int;
    if (version >= 4) return;
    _db.execute('''
      DROP INDEX IF EXISTS idx_events_pubkey_created;
      CREATE INDEX idx_events_pubkey_created
        ON events(pubkey, created_at DESC, id ASC, expiration);
      DROP INDEX IF EXISTS idx_events_kind_created;
      CREATE INDEX idx_events_kind_created
        ON events(kind, created_at DESC, id ASC, expiration);
      DROP INDEX IF EXISTS idx_events_created;
      CREATE INDEX idx_events_created
        ON events(created_at DESC, id ASC, expiration);
    ''');
    _db.execute('PRAGMA user_version = 4');
  }
}
