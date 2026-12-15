/// Borrados y tumbas: NIP-09 (kind 5), NIP-62 (vanish),
/// purga NIP-40 y candidatos por coordenada reemplazable.
///
/// Deletions and tombstones: NIP-09 (kind 5), NIP-62 (vanish),
/// the NIP-40 expiration purge, and replaceable-coordinate
/// candidates. This is the SQLite side of deletion handling;
/// the relay-facing entry points live on `AlmacenSqlite`.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'borrado.dart';
import 'evento.dart';
import 'sqlite_preparadas.dart';

/// Marcas `?, ?, ...` para un `IN` de [n] valores.
///
/// The `?, ?, ...` placeholders for an `IN` list of [n] values.
String marcasSql(int n) => List.filled(n, '?').join(', ');

/// [valores] en lotes de 500: un `IN` por lote queda bajo el
/// límite de variables de cualquier SQLite (999 en los viejos)
/// aunque el kind 5 traiga los 2.000 tags que permite limites.
///
/// [valores] in batches of 500, so one `IN` per batch stays
/// under the bound-variable limit of any SQLite (999 on old
/// builds) even when a kind 5 carries the 2,000 tags the
/// relay limits allow.
Iterable<List<T>> lotesSql<T>(List<T> valores) sync* {
  for (var i = 0; i < valores.length; i += 500) {
    yield valores.sublist(
        i, i + 500 > valores.length ? valores.length : i + 500);
  }
}

/// Primer tag `d` del JSON de tags guardado ('' si no hay),
/// igual que `Evento.identificadorD` sin armar el evento.
///
/// The first `d` tag in stored tags JSON ('' when there is
/// none): the same value as `Evento.identificadorD` without
/// building the event.
String dDesdeTags(String tagsJson) {
  for (final t in jsonDecode(tagsJson) as List) {
    final tag = t as List;
    if (tag.length >= 2 && tag[0] == 'd') return tag[1] as String;
  }
  return '';
}

/// Deletion and tombstone operations over the events tables.
///
/// One instance wraps the open [Database] plus the relay's
/// prepared statements; `AlmacenSqlite` owns it and forwards
/// its public deletion methods here.
class BorradosSqlite {
  /// Creates the helper over an open database and the shared
  /// prepared statements.
  BorradosSqlite(this._db, this._preparadas);

  final Database _db;
  final SentenciasPreparadas _preparadas;

  /// Borra muchos eventos con dos DELETE por lote en vez de dos
  /// sentencias sin preparar por evento: un kind 5 con 1.000 ids
  /// (o un vanish con toda la historia del autor) bloqueaba el
  /// hilo principal decenas de ms solo parseando SQL repetido
  /// (banco/bench_borrado_masivo.dart). El trigger FTS sigue
  /// corriendo por fila borrada, como antes.
  ///
  /// Deletes many events with two DELETEs per batch instead of
  /// two unprepared statements per event, so a kind 5 with
  /// 1,000 ids (or a vanish covering an author's whole
  /// history) does not stall the main thread re-parsing the
  /// same SQL. The FTS trigger still runs per deleted row.
  void borrarEventos(List<String> ids) {
    for (final lote in lotesSql(ids)) {
      _db.execute(
          'DELETE FROM event_tags WHERE event_id IN (${marcasSql(lote.length)})',
          lote);
      _db.execute(
          'DELETE FROM events WHERE id IN (${marcasSql(lote.length)})', lote);
    }
  }

  /// Filas que pueden compartir coordenada con un reemplazable
  /// ([d] null: autor+kind alcanza) o un direccionable ([d] es
  /// su identificador). Antes se cargaban TODOS los eventos
  /// autor+kind con `SELECT *` y se parseaba cada uno en Dart
  /// para comparar el `d`: un autor con 20.000 artículos 30023
  /// pagaba 112,7 ms de mediana por publicación nueva en el
  /// isolate principal (banco/bench_direccionable.py). Ahora los
  /// candidatos salen del índice `event_tags(name, value)` y
  /// solo se parsean esos. Es un superconjunto exacto: si el
  /// primer tag `d` vale [d] hay fila en event_tags, y el caso
  /// [d] vacío cubre también eventos sin tag `d` (su
  /// identificador es ''); el llamador confirma el primer `d`
  /// con [dDesdeTags], así un evento con varios `d` sigue
  /// identificándose por el primero, como antes.
  ///
  /// Rows that may share a coordinate with a replaceable event
  /// ([d] null: author plus kind is enough) or an addressable
  /// one ([d] is its identifier), optionally only those with
  /// `created_at` up to [hasta]. Candidates come from the
  /// `event_tags(name, value)` index instead of loading every
  /// author+kind event; the result is an exact superset and
  /// the caller confirms the first `d` tag with [dDesdeTags],
  /// so an event with several `d` tags is still identified by
  /// the first one. An empty [d] also covers events with no
  /// `d` tag, whose identifier is ''.
  List<Row> candidatosCoordenada(String pubkey, int kind,
      {String? d, int? hasta}) {
    final condHasta = hasta == null ? '' : ' AND e.created_at <= ?';
    final paramsHasta = hasta == null ? const <Object?>[] : [hasta];
    if (d == null) {
      return _db.select(
          'SELECT e.id, e.created_at, e.tags FROM events e '
          'WHERE e.pubkey = ? AND e.kind = ?$condHasta',
          [pubkey, kind, ...paramsHasta]);
    }
    // JOIN desde event_tags(name, value): con `id IN (SELECT ...)`
    // SQLite escaneaba el índice kind de los 20.000 y
    // materializaba todos los tag d (10,9 ms/consulta medidos
    // con EXPLAIN en el banco); el JOIN entra por el índice de
    // tags y toca solo candidatos (0,019 ms).
    final conD = _db.select(
        'SELECT e.id, e.created_at, e.tags FROM events e '
        'JOIN event_tags t ON t.event_id = e.id '
        "AND t.name = 'd' AND t.value = ? "
        'WHERE e.pubkey = ? AND e.kind = ?$condHasta',
        [d, pubkey, kind, ...paramsHasta]);
    if (d.isNotEmpty) return conD;
    // d vacío: también los eventos sin tag d (identificador '').
    return [
      ...conD,
      ..._db.select(
          'SELECT e.id, e.created_at, e.tags FROM events e '
          'WHERE e.pubkey = ? AND e.kind = ?$condHasta AND NOT EXISTS '
          "(SELECT 1 FROM event_tags t WHERE t.event_id = e.id "
          "AND t.name = 'd')",
          [pubkey, kind, ...paramsHasta]),
    ];
  }

  /// NIP-40: borra de SQLite lo ya expirado. Devuelve cuántos.
  /// Con [limite] borra como mucho esa tanda (el camino de cada
  /// consulta, ver limites.dart tandaPurgaExpirados: purgar
  /// 20.000 vencidos de una bloqueaba el hilo principal
  /// 1,45-2,37 s, banco/bench_purga_masiva.dart; lo que queda
  /// no se sirve porque el WHERE de consulta_sql.dart filtra
  /// la expiración). Sin [limite] purga todo (apertura).
  ///
  /// NIP-40: deletes already-expired events from SQLite and
  /// returns how many were removed. [ahoraSegundos] defaults
  /// to the current time; with [limite] at most that batch is
  /// deleted (the per-query path), without it everything is
  /// purged (database open). When nothing has expired this is
  /// a single cheap probe with no write.
  int purgarExpirados([int? ahoraSegundos, int? limite]) {
    final ahora =
        ahoraSegundos ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (limite != null) {
      // La tanda sale por el índice de expiración y se borra
      // en una transacción, como el vanish: dos DELETE por
      // lote de ids (borrarEventos) y un solo commit.
      final ids = [
        for (final f in _preparadas.selectPreparada(
            'SELECT id FROM events WHERE expiration IS NOT NULL '
            'AND expiration < ? LIMIT ?',
            [ahora, limite]))
          f['id'] as String,
      ];
      if (ids.isEmpty) return 0;
      _preparadas.begin.execute();
      try {
        borrarEventos(ids);
        _preparadas.commit.execute();
      } catch (_) {
        _preparadas.rollback.execute();
        rethrow;
      }
      return ids.length;
    }
    // Camino rápido: sin expirados no hay DELETE ni commit de
    // escritura en cada REQ (esto se llama en cada consultar).
    final hay = _preparadas.selectPreparada(
        'SELECT 1 FROM events WHERE expiration IS NOT NULL '
        'AND expiration < ? LIMIT 1',
        [ahora]);
    if (hay.isEmpty) return 0;
    _db.execute(
        'DELETE FROM event_tags WHERE event_id IN (SELECT id FROM events '
        'WHERE expiration IS NOT NULL AND expiration < ?)',
        [ahora]);
    _db.execute(
        'DELETE FROM events WHERE expiration IS NOT NULL AND expiration < ?',
        [ahora]);
    return _db.select('SELECT changes() AS c').first['c'] as int;
  }

  /// NIP-09: true si el autor ya pidió borrar este evento (por id,
  /// o por coordenada con created_at <= el del pedido de borrado).
  /// La tumba guarda la pubkey de quien borró: nadie puede
  /// pre-borrar eventos ajenos.
  ///
  /// NIP-09: true when the author already asked to delete this
  /// event, by id or by coordinate with `created_at` up to the
  /// deletion request's. Tombstones record who deleted, so
  /// nobody can pre-delete someone else's events; the one
  /// exception is NIP-59, where the recipient of a gift wrap
  /// (kind 1059) may tombstone the wrap that `p`-tags them.
  bool estaBorrado(Evento e) {
    // Prepared: lo paga cada EVENT en el handler (y guardar);
    // sin preparar eran ~9 µs de parseo SQL por evento
    // (banco/bench_guardar.dart).
    if (_preparadas.borradoId.select([e.id, e.pubkey]).isNotEmpty) return true;
    // NIP-59: el destinatario que borró el wrap 1059 que le
    // p-taguea deja tumba a su nombre; si el wrap vuelve a
    // entrar (lo firma la clave descartable, no él), no resucita.
    // No un SELECT por p: un wrap puede traer ~1.800
    // destinatarios en el mensaje de 128 KiB y el duplicado
    // exacto (que saltea Schnorr) repetía los ~1.800 selects
    // en el hilo principal — 17,1 ms/op medidos con
    // banco/bench_wrap_borrado.dart. Las tumbas de un id son
    // normalmente cero o una, así que se traen por la PK
    // (tope 65) y se cruzan con los p en Dart; solo si alguien
    // sembró más de 64 tumbas para el mismo id se prueba por
    // lotes IN de 500, acotado igual.
    if (e.kind == 1059) {
      final tumbas = _preparadas.selectPreparada(
          'SELECT pubkey FROM borrados_id WHERE id = ? LIMIT 65', [e.id]);
      if (tumbas.length <= 64) {
        if (tumbas.isNotEmpty) {
          final quienes = {for (final f in tumbas) f['pubkey'] as String};
          for (final t in e.tags) {
            if (t.length >= 2 && t[0] == 'p' && quienes.contains(t[1])) {
              return true;
            }
          }
        }
      } else {
        final destinatarios = <String>{
          for (final t in e.tags)
            if (t.length >= 2 && t[0] == 'p') t[1],
        }.toList();
        for (final lote in lotesSql(destinatarios)) {
          final hay = _preparadas.selectPreparada(
              'SELECT 1 FROM borrados_id WHERE id = ? '
              'AND pubkey IN (${marcasSql(lote.length)}) LIMIT 1',
              [e.id, ...lote]);
          if (hay.isNotEmpty) return true;
        }
      }
    }
    if (e.esReemplazable || e.esDireccionable) {
      final d = e.esDireccionable ? e.identificadorD : '';
      final porCoord = _preparadas.borradoCoord.select([e.kind, e.pubkey, d]);
      if (porCoord.isNotEmpty &&
          e.createdAt <= (porCoord.first['hasta'] as int)) {
        return true;
      }
    }
    return false;
  }

  /// Aplica un kind 5 (NIP-09): borra lo referenciado y deja tumba
  /// para que no se pueda re-publicar. Solo el autor puede borrar
  /// lo suyo, con una excepción NIP-59: el destinatario de un
  /// gift wrap 1059 puede borrar el wrap que le p-taguea (lo
  /// firmó una clave descartable, no él). Si algún objetivo es
  /// ajeno no se aplica nada y se devuelve el motivo (como el

  /// rollback de rust-nostr). null si se aplicó.
  ///
  /// Applies a kind 5 deletion request (NIP-09): deletes the
  /// referenced events and leaves tombstones so they cannot be
  /// republished. Only the author may delete their own events,
  /// with the NIP-59 exception that a gift wrap's recipient
  /// may delete the wrap `p`-tagging them. If any target
  /// belongs to someone else nothing is applied and the
  /// rejection reason is returned; null means it applied.
  String? aplicarBorrado(Evento e) {
    final borrado = Borrado.desdeEvento(e);
    // Por lotes, no por id: un kind 5 puede traer ~1.000 ids en
    // un mensaje (tope 128 KiB) y el camino viejo corría tres
    // sentencias sin preparar por id —36 ms de mediana en el
    // hilo principal con banco/bench_borrado_masivo.dart,
    // repetible 20 veces/s por conexión—. La semántica es la
    // misma: primero se valida que ningún objetivo sea ajeno
    // (si uno lo es, no se aplica nada), después tumbas y
    // borrado en una transacción. Todo es sincrónico en este
    // isolate: entre validar y borrar no se intercala otro
    // EVENT.
    final ids = borrado.ids.toSet().toList();
    final existentes = <String, (String, int)>{};
    for (final lote in lotesSql(ids)) {
      for (final f in _db.select(
          'SELECT id, pubkey, kind FROM events '
          'WHERE id IN (${marcasSql(lote.length)})',
          lote)) {
        existentes[f['id'] as String] =
            (f['pubkey'] as String, f['kind'] as int);
      }
    }
    // Ajenos: solo pasan los gift wrap 1059 p-tagueados a quien
    // borra (NIP-59); cualquier otro ajeno rechaza todo.
    final wrapsAjenos = <String>[];
    for (final entrada in existentes.entries) {
      if (entrada.value.$1 == e.pubkey) continue;
      if (entrada.value.$2 != 1059) {
        return 'invalid: no podés borrar eventos de otro autor (NIP-09)';
      }
      wrapsAjenos.add(entrada.key);
    }
    final wrapsParaMi = <String>{};
    for (final lote in lotesSql(wrapsAjenos)) {
      for (final f in _db.select(
          'SELECT event_id FROM event_tags WHERE name = ? AND value = ? '
          'AND event_id IN (${marcasSql(lote.length)})',
          ['p', e.pubkey, ...lote])) {
        wrapsParaMi.add(f['event_id'] as String);
      }
    }
    if (wrapsParaMi.length != wrapsAjenos.length) {
      return 'invalid: no podés borrar eventos de otro autor (NIP-09)';
    }
    for (final c in borrado.coordenadas) {
      if (c.pubkey != e.pubkey) {
        return 'invalid: no podés borrar eventos de otro autor (NIP-09)';
      }
    }
    _preparadas.begin.execute();
    try {
      for (final lote in lotesSql(ids)) {
        _db.execute(
            'INSERT OR IGNORE INTO borrados_id (id, pubkey) VALUES '
            '${List.filled(lote.length, '(?, ?)').join(', ')}',
            [
              for (final id in lote) ...[id, e.pubkey]
            ]);
      }
      // Propios y wraps para mí, decididos antes de borrar: si
      // se borraran primero los tags, el p que habilita el
      // borrado del wrap ya no estaría.
      final aBorrar = <String>{
        for (final entrada in existentes.entries)
          if (entrada.value.$1 == e.pubkey || wrapsParaMi.contains(entrada.key))
            entrada.key,
      };
      for (final lote in lotesSql(borrado.coordenadas)) {
        _db.execute(
            'INSERT INTO borrados_coord (kind, pubkey, d, hasta) VALUES '
            '${List.filled(lote.length, '(?, ?, ?, ?)').join(', ')} '
            'ON CONFLICT(kind, pubkey, d) DO UPDATE SET '
            'hasta = MAX(hasta, excluded.hasta) '
            // Sin el WHERE, re-aplicar el mismo kind 5 duplicado
            // re-escribía cada tumba aunque `hasta` no cambiara.
            'WHERE excluded.hasta > borrados_coord.hasta',
            [
              for (final c in lote) ...[
                c.kind,
                c.pubkey,
                c.dNormalizado,
                e.createdAt
              ]
            ]);
      }
      aBorrar.addAll(_idsPorCoordenadas(borrado.coordenadas, e.createdAt));
      borrarEventos(aBorrar.toList());
      _preparadas.commit.execute();
    } catch (_) {
      _preparadas.rollback.execute();
      rethrow;
    }
    return null;
  }

  /// Ids que caen por las coordenadas `a` de un kind 5, con
  /// `created_at <= hasta`. Agrupado, no una consulta por
  /// coordenada: 1.200 coordenadas distintas del mismo autor
  /// pagaban 1.200 SELECT sin preparar en el hilo principal
  /// (25,5 ms por OK duplicado, banco/bench_borrado_coords.py;
  /// agrupado baja a 9,6 ms,
  /// igual que las repetidas que deduplica borrado.dart).
  /// Reemplazables: una consulta por (kind, pubkey), el `d` no
  /// identifica. Direccionables: una por (kind, pubkey) y lote
  /// de 500 valores `d` por el índice de tags, confirmando el
  /// primer `d` de cada candidato como en [candidatosCoordenada]
  /// (un segundo `d` que coincide no identifica al evento); el
  /// `d` vacío suma además los eventos sin tag `d`, una vez por
  /// grupo. Coordenadas de kinds que no son reemplazables ni
  /// direccionables no borran nada, como antes (la tumba igual
  /// se deja: la pone el llamador para todas).
  Set<String> _idsPorCoordenadas(List<Coordenada> coordenadas, int hasta) {
    final ids = <String>{};
    final reemplazables = <(int, String)>{};
    final direccionables = <(int, String), Set<String>>{};
    for (final c in coordenadas) {
      if (c.esReemplazable) {
        reemplazables.add((c.kind, c.pubkey));
      } else if (c.esDireccionable) {
        direccionables.putIfAbsent((c.kind, c.pubkey), () => {}).add(c.d);
      }
    }
    for (final (kind, pubkey) in reemplazables) {
      for (final f in candidatosCoordenada(pubkey, kind, hasta: hasta)) {
        ids.add(f['id'] as String);
      }
    }
    for (final entrada in direccionables.entries) {
      final (kind, pubkey) = entrada.key;
      final ds = entrada.value;
      for (final lote in lotesSql(ds.toList())) {
        final filas = _db.select(
            'SELECT e.id, e.tags FROM events e '
            'JOIN event_tags t ON t.event_id = e.id '
            "AND t.name = 'd' AND t.value IN (${marcasSql(lote.length)}) "
            'WHERE e.pubkey = ? AND e.kind = ? AND e.created_at <= ?',
            [...lote, pubkey, kind, hasta]);
        for (final f in filas) {
          if (ds.contains(dDesdeTags(f['tags'] as String))) {
            ids.add(f['id'] as String);
          }
        }
      }
      if (ds.contains('')) {
        final filas = _db.select(
            'SELECT e.id FROM events e '
            'WHERE e.pubkey = ? AND e.kind = ? AND e.created_at <= ? '
            'AND NOT EXISTS (SELECT 1 FROM event_tags t '
            "WHERE t.event_id = e.id AND t.name = 'd')",
            [pubkey, kind, hasta]);
        for (final f in filas) {
          ids.add(f['id'] as String);
        }
      }
    }
    return ids;
  }

  /// NIP-62: borra todo lo del autor hasta [hasta] y los gift
  /// wraps 1059 que lo p-taguean. Devuelve cuántos eventos cayeron.
  ///
  /// NIP-62: deletes everything by the author up to [hasta],
  /// plus the gift wraps (kind 1059) that `p`-tag them, in one
  /// transaction. Returns how many events were removed.
  int aplicarVanish(String pubkey, int hasta) {
    final ids = _db.select(
        'SELECT id FROM events WHERE pubkey = ? AND created_at <= ? '
        'UNION SELECT e.id FROM events e JOIN event_tags t '
        'ON t.event_id = e.id WHERE e.kind = 1059 AND t.name = ? '
        'AND t.value = ? AND e.created_at <= ?',
        [pubkey, hasta, 'p', pubkey, hasta]);
    // Por lotes y en una transacción: dos DELETE sin preparar
    // con autocommit por evento hacían el vanish de un autor
    // con historia larga un bloqueo largo del hilo principal.
    _preparadas.begin.execute();
    try {
      borrarEventos([for (final f in ids) f['id'] as String]);
      _preparadas.commit.execute();
    } catch (_) {
      _preparadas.rollback.execute();
      rethrow;
    }
    return ids.length;
  }
}
