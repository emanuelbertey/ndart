/// Guardado de eventos: duplicados, tumbas y reemplazo por
/// coordenada (reemplazables/direccionables NIP-01), en una
/// sola transacción.
///
/// Storing events: duplicates, tombstones and replacement by
/// coordinate (replaceable/addressable events, NIP-01), all
/// in a single transaction.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'borrados_sqlite.dart';
import 'evento.dart';
import 'expiracion.dart';
import 'sqlite_preparadas.dart';

/// Guarda eventos en SQLite aplicando las reglas de NIP-01
/// (duplicado, reemplazable y direccionable), las tumbas de
/// borrado y la expiración de NIP-40.
///
/// Stores events in SQLite applying the NIP-01 rules
/// (duplicate, replaceable and addressable), the deletion
/// tombstones and NIP-40 expiration.
class GuardadoSqlite {
  /// Crea el guardado sobre la base abierta, con sus
  /// sentencias preparadas y el control de borrados.
  ///
  /// Creates the store on the open database, with its
  /// prepared statements and the deletion checks.
  GuardadoSqlite(this._db, this._preparadas, this._borrados);

  // La base la usan las sentencias preparadas; acá queda para
  // consultas futuras del guardado sin cambiar el constructor.
  // The prepared statements use the database; it is kept here
  // for future store queries without changing the constructor.
  // ignore: unused_field
  final Database _db;
  final SentenciasPreparadas _preparadas;
  final BorradosSqlite _borrados;

  /// true si se guardó, false si ya existía o quedó reemplazado
  /// por uno más nuevo (reemplazable/direccionable, NIP-01).
  ///
  /// Stores [e] and returns true when it was stored. Returns
  /// false when it already existed, was deleted (tombstone),
  /// had expired (NIP-40), or lost to a newer event at the
  /// same replaceable/addressable coordinate (NIP-01); when
  /// it wins, the older events at that coordinate are removed
  /// in the same transaction. On ties the smaller id wins.
  bool guardar(Evento e) {
    final expiracion = Expiracion.desdeEvento(e);
    if (expiracion.expirado) return false; // NIP-40
    // Duplicado y borrado se descartan sin abrir transacción de
    // escritura: re-publicar lo ya guardado es el caso común
    // entre relays y no escribe nada (banco/bench_guardar.dart:
    // 14-22 µs el duplicado con BEGIN IMMEDIATE + COMMIT vacíos
    // y selects sin preparar). guardar es sincrónico en el hilo
    // principal, así que entre el chequeo y el BEGIN no se
    // intercala otro EVENT; el _preparadas.existe se repite adentro por si
    // otro proceso escribió la misma base en el medio.
    // Duplicates and deletions are dropped without opening a
    // write transaction: re-publishing what is already stored
    // is the common case between relays and writes nothing.
    // guardar is synchronous on the main thread, so no other
    // EVENT interleaves between the check and the BEGIN; the
    // existence check repeats inside in case another process
    // wrote to the same database in between.
    if (_preparadas.existe.select([e.id]).isNotEmpty) return false;
    if (_borrados.estaBorrado(e)) return false;
    // Una sola transacción: un commit por evento (antes cada
    // sentencia autocommitía con su fsync) y atómico si falla.
    // A single transaction: one commit per event (before, each
    // statement autocommitted with its own fsync) and atomic
    // if anything fails.
    _preparadas.begin.execute();
    try {
      if (_preparadas.existe.select([e.id]).isNotEmpty) {
        _preparadas.commit.execute();
        return false;
      }
      if (e.esReemplazable || e.esDireccionable) {
        final filas = _borrados.candidatosCoordenada(e.pubkey, e.kind,
            d: e.esDireccionable ? e.identificadorD : null);
        for (final f in filas) {
          if (e.esDireccionable &&
              dDesdeTags(f['tags'] as String) != e.identificadorD) {
            continue;
          }
          final otroId = f['id'] as String;
          final otroCreado = f['created_at'] as int;
          final ganaOtro = otroCreado > e.createdAt ||
              (otroCreado == e.createdAt && otroId.compareTo(e.id) < 0);
          if (ganaOtro) {
            _preparadas.commit.execute();
            return false;
          }
          _preparadas.borrarEvento(otroId);
        }
      }
      _preparadas.insert.execute([
        e.id,
        e.pubkey,
        e.createdAt,
        e.kind,
        jsonEncode(e.tags),
        e.content,
        e.sig,
        expiracion.timestamp,
      ]);
      _preparadas.indexarTags(e.id, e.createdAt, e.tags);
      _preparadas.commit.execute();
      return true;
    } catch (_) {
      _preparadas.rollback.execute();
      rethrow;
    }
  }
}
