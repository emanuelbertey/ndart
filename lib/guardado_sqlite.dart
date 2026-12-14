/// Guardado de eventos: duplicados, tumbas y reemplazo por
/// coordenada (reemplazables/direccionables NIP-01), en una
/// sola transacción.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'borrados_sqlite.dart';
import 'evento.dart';
import 'expiracion.dart';
import 'sqlite_preparadas.dart';

class GuardadoSqlite {
  GuardadoSqlite(this._db, this._preparadas, this._borrados);

  // La base la usan las sentencias preparadas; acá queda para
  // consultas futuras del guardado sin cambiar el constructor.
  // ignore: unused_field
  final Database _db;
  final SentenciasPreparadas _preparadas;
  final BorradosSqlite _borrados;

  /// true si se guardó, false si ya existía o quedó reemplazado
  /// por uno más nuevo (reemplazable/direccionable, NIP-01).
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
    if (_preparadas.existe.select([e.id]).isNotEmpty) return false;
    if (_borrados.estaBorrado(e)) return false;
    // Una sola transacción: un commit por evento (antes cada
    // sentencia autocommitía con su fsync) y atómico si falla.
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
