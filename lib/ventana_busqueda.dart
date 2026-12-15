/// Ventana reciente acotada para `search` NIP-50: rankea en
/// Dart solo los eventos recientes y cae a la consulta exacta
/// FTS/LIKE para términos raros o viejos.
///
/// Bounded recent window for NIP-50 `search`: it ranks only
/// recent events in Dart and falls back to the exact FTS/LIKE
/// query for rare or old terms. Ranking every match does not
/// bound the cost, so common terms are answered from a recent
/// window ordered by relevance inside that window, while rare
/// terms keep the exact whole-history answer.
library;

import 'package:sqlite3/sqlite3.dart';

import 'consulta_sql.dart';
import 'sqlite_preparadas.dart';

/// La ventana reciente de búsqueda sobre las sentencias
/// preparadas del almacén.
///
/// The recent search window, built on the store's prepared
/// statements. It serves the NIP-50 `search` field for common
/// terms without ranking the whole history; see
/// [filasVentanaBusqueda] for when it answers and when it
/// declines so the exact query runs instead.
class VentanaBusqueda {
  /// Crea la ventana sobre las sentencias preparadas dadas.
  ///
  /// Creates the window over the given prepared statements,
  /// which it reuses for every window and result query.
  VentanaBusqueda(this._preparadas);

  final SentenciasPreparadas _preparadas;

  /// Ventana reciente para `search` NIP-50, o null si hay que
  /// caer a la consulta exacta de siempre.
  ///
  /// Rankear TODAS las coincidencias no acota: con 60.000 kind 1
  /// sembrados, un término común costaba ~125 ms por REQ
  /// limit=10 aun con FTS (bm25 puntúa los 60.000 candidatos;
  /// el MATCH solo ya enumera ~22 ms) y uno corto común (`de`,
  /// sin trigramas) ~150 ms de escaneo LIKE + relevancia, todo
  /// en el hilo principal y repetible 20 veces/s por conexión
  /// (banco/bench_busqueda.py). Acá se traen los eventos más
  /// recientes que cumplen el resto del filtro (ventana de
  /// 1.000, o 2.000 si el limit es grande; sale del índice
  /// created_at) y se prueban/rankean los términos en Dart por
  /// apariciones, la misma relevancia del camino corto. Si la
  /// ventana ya trae `limite + 1` coincidencias, alcanza: el
  /// orden es por relevancia dentro de la ventana reciente, no
  /// de toda la historia — el compromiso que acota el costo a
  /// la ventana (por tandas desde 100: el término muy común ni
  /// trae la ventana entera). Si la ventana
  /// se agota sin llenarse, es exacto igual. Solo si la ventana
  /// llena no alcanza (término raro o viejo) se devuelve null y
  /// corre la consulta exacta FTS/LIKE, que en ese caso es
  /// barata porque hay pocas coincidencias que rankear.
  ///
  /// Recent-window rows for a NIP-50 `search`, or null when the
  /// caller must fall back to the exact query. [columnas] is
  /// the column list to serve, [consulta] the filter already
  /// translated to SQL (its search terms are matched here),
  /// [porton] and [portonG] the privacy and group gate clauses
  /// with their parameters, and [limite] the requested limit.
  ///
  /// Ranking every match does not bound the cost: with 60,000
  /// seeded kind 1 events, a common term cost about 125 ms per
  /// REQ with limit 10 even with FTS (bm25 scores all 60,000
  /// candidates; the MATCH alone enumerates for about 22 ms)
  /// and a short common one (`de`, with no trigrams) about
  /// 150 ms of LIKE scan plus relevance, all on the main
  /// thread and repeatable 20 times per second per connection.
  /// Here the most recent events matching the rest of the
  /// filter are fetched instead (a window of 1,000, or 2,000
  /// when the limit is large, served by the created_at index)
  /// and the terms are tested and ranked in Dart by
  /// occurrences, the same relevance as the short path. When
  /// the window already holds `limite + 1` matches that is
  /// enough: ordering is by relevance inside the recent
  /// window, not over the whole history, which is the
  /// trade-off that bounds the cost to the window (fetched in
  /// batches from 100, so a very common term never fetches
  /// the whole window). If the window runs out unfilled, the
  /// answer is exact anyway. Only when a full window is not
  /// enough (a rare or old term) does this return null and
  /// the exact FTS/LIKE query run, which is cheap in that
  /// case because there are few matches to rank. An empty
  /// list means the window was exhausted with no matches.
  List<Row>? filasVentanaBusqueda({
    required String columnas,
    required ConsultaSql consulta,
    required String porton,
    required List<Object?> paramsPorton,
    required String portonG,
    required List<Object?> paramsG,
    required int limite,
  }) {
    final ventana = limite <= 100 ? 1000 : 2000;
    // Por tandas: un término muy común llena el limit con los
    // 200 recientes y no paga traer la ventana entera; uno raro
    // extiende a la ventana completa antes de caer a la exacta
    // (traer 1.000 contenidos costaba ~3 ms aunque el término
    // apareciera 6 veces en toda la base).
    // In batches: a very common term fills the limit from the
    // 200 most recent events and never pays for the whole
    // window; a rare one extends to the full window before
    // falling back to the exact query (fetching 1,000 contents
    // cost about 3 ms even when the term appeared 6 times in
    // the whole database).
    final primera = limite + 1 < 100 ? 100 : limite + 1;
    // (relevancia, created_at, id) de cada coincidencia.
    final coincidencias = <(int, int, String)>[];
    var examinados = 0;
    var agotada = false;
    for (final hasta in [primera, ventana]) {
      if (hasta <= examinados) continue;
      final recientes = _preparadas.selectPreparada(
        'SELECT events.id AS id, events.created_at AS created_at, '
        'events.content AS content FROM events '
        'WHERE ${consulta.whereSinSearch} AND $porton AND $portonG '
        'ORDER BY events.created_at DESC, events.id ASC LIMIT ? OFFSET ?',
        [
          ...consulta.paramsSinSearch,
          ...paramsPorton,
          ...paramsG,
          hasta - examinados,
          examinados
        ],
      );
      if (recientes.length < hasta - examinados) agotada = true;
      examinados += recientes.length;
      for (final f in recientes) {
        // LIKE de SQLite baja solo ASCII y los términos ya vienen
        // en minúsculas: bajar igual en Dart da la misma
        // semántica de subcadena literal que el camino exacto.
        // SQLite LIKE lowercases ASCII only and the terms
        // already arrive lowercased: lowercasing the same way
        // in Dart gives the same literal-substring semantics
        // as the exact path.
        final bajo = _bajarAscii(f['content'] as String);
        var relevancia = 0;
        var coincide = true;
        for (final termino in consulta.terminos) {
          final apariciones = _apariciones(bajo, termino);
          if (apariciones == 0) {
            coincide = false;
            break;
          }
          relevancia += apariciones;
        }
        if (coincide) {
          coincidencias
              .add((relevancia, f['created_at'] as int, f['id'] as String));
        }
      }
      if (agotada || coincidencias.length >= limite + 1) break;
      // Ninguna en la primera tanda: es raro (o viejo), extender
      // la ventana solo suma fetch antes de la exacta, que con
      // pocas coincidencias ya es barata por FTS.
      // None in the first batch: the term is rare (or old), so
      // extending the window only adds fetch before the exact
      // query, which with few matches is already cheap via
      // FTS.
      if (coincidencias.isEmpty) return null;
    }
    if (!agotada && coincidencias.length < limite + 1) {
      return null; // raro/viejo: que lo resuelva la exacta
    }
    coincidencias.sort((a, b) {
      var c = b.$1.compareTo(a.$1);
      if (c != 0) return c;
      c = b.$2.compareTo(a.$2);
      return c != 0 ? c : a.$3.compareTo(b.$3);
    });
    final ids = [for (final c in coincidencias.take(limite + 1)) c.$3];
    if (ids.isEmpty) return const [];
    // Las columnas pedidas solo para las filas que se sirven
    // (armar el JSON de las 1.000 de la ventana costaría más
    // que la ventana misma). Los portones ya se aplicaron al
    // armar la ventana y todo esto es sincrónico.
    // The requested columns only for the rows actually served
    // (building JSON for all 1,000 window rows would cost
    // more than the window itself). The gates were already
    // applied while building the window and all of this is
    // synchronous.
    final marcas = List.filled(ids.length, '?').join(', ');
    final filas = _preparadas.selectPreparada(
        'SELECT $columnas FROM events WHERE events.id IN ($marcas)', ids);
    final porId = {for (final f in filas) f['id'] as String: f};
    return [
      for (final id in ids)
        if (porId[id] != null) porId[id]!
    ];
  }

  /// Minúsculas solo ASCII, como el `lower()`/LIKE de SQLite.
  ///
  /// ASCII-only lowercasing, like SQLite `lower()` and LIKE:
  /// non-ASCII letters keep their case, so Dart matching
  /// agrees with the exact SQL path.
  static String _bajarAscii(String s) {
    List<int>? unidades;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c >= 0x41 && c <= 0x5A) {
        unidades ??= s.codeUnits.toList();
        unidades[i] = c + 32;
      }
    }
    return unidades == null ? s : String.fromCharCodes(unidades);
  }

  /// Caracteres que [termino] ocupa en [bajo] sin solaparse:
  /// la misma cuenta que la expresión SQL de relevancia
  /// (`length - length(replace(lower(content), termino, ''))`).
  ///
  /// Characters [termino] occupies in [bajo] without
  /// overlapping: the same count as the SQL relevance
  /// expression, so window ranking matches exact ranking.
  static int _apariciones(String bajo, String termino) {
    var total = 0;
    var desde = 0;
    while (true) {
      final i = bajo.indexOf(termino, desde);
      if (i < 0) return total;
      total += termino.length;
      desde = i + termino.length;
    }
  }
}
