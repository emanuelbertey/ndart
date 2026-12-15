/// Sentencias SQLite preparadas y caches acotadas del almacén:
/// el camino caliente prepara una vez y reusa (persistent).
///
/// Prepared SQLite statements and bounded caches for the store:
/// the hot path prepares once and reuses (persistent).
library;

import 'package:sqlite3/sqlite3.dart';

import 'cache_lru.dart';
import 'config_relay.dart';

/// Prepared statements and bounded caches owned by the store.
///
/// Each statement is prepared lazily on first use and then
/// reused; the two caches (SELECT shapes and tag INSERTs by
/// tag count) are byte-budgeted with LRU eviction so varied
/// client input cannot grow them without limit.
class SentenciasPreparadas {
  /// Creates the holder over an open database; [config]
  /// defaults to the relay's current configuration.
  SentenciasPreparadas(this._db, [ConfigRelay? config])
      : config = config ?? ConfigRelay.actual;

  final Database _db;

  /// Config: [cache] preparadas_mb es el presupuesto propio de
  /// estas caches (mitad SELECTs, mitad INSERT de tags), con
  /// desalojo LRU por bytes estimados.
  ///
  /// Configuration: the preparadas_mb cache setting is these
  /// caches' own budget (half for SELECTs, half for tag
  /// INSERTs), with LRU eviction by estimated bytes.
  final ConfigRelay config;

  // Prepared statements del camino caliente (paquete sqlite3:
  // prepare una vez, execute con parámetros; persistent = reuso).
  PreparedStatement? _stmtInsert;
  PreparedStatement? _stmtExiste;
  PreparedStatement? _stmtExisteConFirma;
  PreparedStatement? _stmtFilaPorId;
  PreparedStatement? _stmtBorradoId;
  PreparedStatement? _stmtBorradoCoord;
  PreparedStatement? _stmtBegin;
  PreparedStatement? _stmtCommit;
  PreparedStatement? _stmtRollback;
  PreparedStatement? _stmtBorrarTags;
  PreparedStatement? _stmtBorrarEvento;

  // BEGIN/COMMIT/ROLLBACK preparados: `guardar` los corría con
  // `_db.execute`, que re-parsea el SQL en cada evento nuevo
  // (~1,4 µs el par vacío). Con el INSERT de tags cacheado por
  // cantidad (abajo), la transacción+tags de 2 baja de ~44 a
  // ~38 µs (banco/bench_transaccion.dart, rondas alternadas).
  /// Prepared BEGIN IMMEDIATE, reused instead of re-parsing
  /// the SQL on every stored event.
  PreparedStatement get begin =>
      _stmtBegin ??= _db.prepare('BEGIN IMMEDIATE', persistent: true);
  /// Prepared COMMIT, reused on the hot path.
  PreparedStatement get commit =>
      _stmtCommit ??= _db.prepare('COMMIT', persistent: true);
  /// Prepared ROLLBACK, reused on the hot path.
  PreparedStatement get rollback =>
      _stmtRollback ??= _db.prepare('ROLLBACK', persistent: true);

  /// Prepared INSERT of one row into the events table, with
  /// eight bound parameters.
  PreparedStatement get insert => _stmtInsert ??= _db.prepare(
      'INSERT INTO events '
      '(id, pubkey, created_at, kind, tags, content, sig, expiration) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      persistent: true);

  /// Prepared existence check of an event id.
  PreparedStatement get existe => _stmtExiste ??=
      _db.prepare('SELECT 1 FROM events WHERE id = ?', persistent: true);

  /// Prepared existence check of an event id together with
  /// its signature.
  PreparedStatement get existeConFirma => _stmtExisteConFirma ??= _db.prepare(
      'SELECT 1 FROM events WHERE id = ? AND sig = ?',
      persistent: true);

  /// Fila completa por id, para comparar el duplicado exacto
  /// campo a campo (AlmacenSqlite.esDuplicadoExacto).
  ///
  /// Full row by id, to compare an exact duplicate field by
  /// field.
  PreparedStatement get filaPorId => _stmtFilaPorId ??= _db.prepare(
      'SELECT pubkey, created_at, kind, tags, content, sig '
      'FROM events WHERE id = ?',
      persistent: true);

  /// Prepared check for a deletion tombstone by event id and
  /// author.
  PreparedStatement get borradoId => _stmtBorradoId ??= _db.prepare(
      'SELECT 1 FROM borrados_id WHERE id = ? AND pubkey = ?',
      persistent: true);

  /// Prepared lookup of a coordinate deletion tombstone's
  /// cutoff time by kind, author and d value.
  PreparedStatement get borradoCoord => _stmtBorradoCoord ??= _db.prepare(
      'SELECT hasta FROM borrados_coord '
      'WHERE kind = ? AND pubkey = ? AND d = ?',
      persistent: true);

  /// Cache de SELECT preparadas por texto SQL: la forma de la
  /// consulta se repite entre REQ (mismos filtros, portones y
  /// orden), pero `_db.select` re-parseaba el SQL en cada una
  /// (~9 µs medidos con banco/bench_purga.dart: la purga sola
  /// costaba 9,8 µs/op sin nada que purgar, ~15% de un REQ
  /// limit=1). Acotada por su mitad de preparadas_mb con
  /// desalojo LRU por bytes (SQL + ~1 KiB de statement): un
  /// cliente que varía la cantidad de valores del filtro
  /// genera formas nuevas, pero no puede hacer crecer la cache
  /// sin límite. Todo el acceso es sincrónico en un isolate,
  /// así que reusar/cerrar statements no se intercala con otra
  /// consulta en vuelo.
  //
  // Cache of prepared SELECTs keyed by SQL text: the query
  // shape repeats across REQs, and re-parsing cost about
  // 9 microseconds each. Bounded by its half of the budget
  // with LRU eviction; all access is synchronous in one
  // isolate, so reuse never interleaves with a running query.
  late final _selectsPreparadas = CacheLruBytes<String, PreparedStatement>(
    presupuestoBytes: config.bytesPreparadas ~/ 2,
    estimarBytes: (sql, _) => sql.length + 1024,
  );

  /// Runs [sql] with [params] through the prepared-SELECT
  /// cache, preparing and caching it on first sight and
  /// closing any statement the cache evicts.
  ResultSet selectPreparada(String sql, List<Object?> params) {
    var stmt = _selectsPreparadas[sql];
    if (stmt == null) {
      stmt = _db.prepare(sql, persistent: true);
      for (final (_, desalojada) in _selectsPreparadas.guardar(sql, stmt)) {
        desalojada.close();
      }
    }
    return stmt.select(params);
  }

  // INSERT de tags preparado por cantidad de tags útiles: la
  // forma se repite entre eventos (2-5 tags típicos) y armar +
  // parsear el multi-fila por evento costaba ~4-5 µs de los
  // ~257 µs de guardar uno nuevo. Cache acotada como la de
  // SELECTs: variar la cantidad no la hace crecer sin límite.
  late final _insertTagsPorCantidad = CacheLruBytes<int, PreparedStatement>(
    presupuestoBytes: config.bytesPreparadas ~/ 2,
    estimarBytes: (cantidad, _) => 512 + cantidad * 16,
  );

  /// Indexes the single-letter tags of an event into
  /// event_tags, deduplicated by name and value, through a
  /// multi-row INSERT prepared per useful-tag count.
  void indexarTags(String eventId, int createdAt, List<List<String>> tags) {
    // Sin repetidos (nombre, valor): la PK de event_tags ya los
    // descartaba con INSERT OR IGNORE, pero igual se armaba el
    // multi-fila entero y SQLite lo ejecutaba fila por fila —
    // una nota con 2.000 tags ['e','x'] idénticos (entra en el
    // tope de mensaje) costaba 6,6-11,5 ms de guardar en el
    // hilo principal contra ~2,3 ms de una honesta de 2 tags,
    // casi todo insertar 1.999 filas que la PK tiraba; sin
    // repetidos baja a ~3,8 ms (lo que queda es serializar y
    // guardar los 2.000 tags del evento). El conjunto
    // de resultados es el mismo; solo deja de pagarse el
    // descarte. Medido con .tmp/bench_tags_repetidos.dart.
    //
    // Deduplicated by (name, value): the event_tags primary
    // key already dropped repeats via INSERT OR IGNORE, but
    // the whole multi-row statement was still built and run
    // row by row — a note with 2,000 identical ['e','x'] tags
    // (it fits the message cap) cost 6.6-11.5 ms to store
    // on the main thread against about 2.3 ms for an honest
    // 2-tag note, almost all of it inserting 1,999 rows the
    // key then threw away; deduplicated it drops to about
    // 3.8 ms (what remains is serializing and storing the
    // event's 2,000 tags). The stored set is the same; only
    // paying for the discard stops.
    final vistos = <(String, String)>{};
    final utiles = [
      for (final t in tags)
        if (t.length >= 2 && t[0].length == 1 && vistos.add((t[0], t[1]))) t,
    ];
    if (utiles.isEmpty) return;
    var stmt = _insertTagsPorCantidad[utiles.length];
    if (stmt == null) {
      stmt = _db.prepare(
          'INSERT OR IGNORE INTO event_tags '
          '(event_id, name, value, created_at) VALUES '
          '${List.filled(utiles.length, '(?, ?, ?, ?)').join(', ')}',
          persistent: true);
      for (final (_, desalojada)
          in _insertTagsPorCantidad.guardar(utiles.length, stmt)) {
        desalojada.close();
      }
    }
    stmt.execute([
      for (final t in utiles) ...[eventId, t[0], t[1], createdAt]
    ]);
  }

  /// Deletes an event and its indexed tags by [id], through
  /// prepared statements.
  void borrarEvento(String id) {
    (_stmtBorrarTags ??= _db.prepare(
            'DELETE FROM event_tags WHERE event_id = ?',
            persistent: true))
        .execute([id]);
    (_stmtBorrarEvento ??=
            _db.prepare('DELETE FROM events WHERE id = ?', persistent: true))
        .execute([id]);
  }

  /// Cierra todas las sentencias preparadas y caches.
  ///
  /// Closes every prepared statement and both caches.
  void cerrar() {
    _stmtInsert?.close();
    _stmtExiste?.close();
    _stmtExisteConFirma?.close();
    _stmtFilaPorId?.close();
    _stmtBorradoId?.close();
    _stmtBorradoCoord?.close();
    _stmtBegin?.close();
    _stmtCommit?.close();
    _stmtRollback?.close();
    _stmtBorrarTags?.close();
    _stmtBorrarEvento?.close();
    for (final stmt in _insertTagsPorCantidad.values) {
      stmt.close();
    }
    _insertTagsPorCantidad.clear();
    for (final stmt in _selectsPreparadas.values) {
      stmt.close();
    }
    _selectsPreparadas.clear();
  }
}
