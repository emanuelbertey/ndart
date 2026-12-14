/// Ventana reciente acotada para `search` NIP-50: rankea en
/// Dart solo los eventos recientes y cae a la consulta exacta
/// FTS/LIKE para términos raros o viejos.
library;

import 'package:sqlite3/sqlite3.dart';

import 'consulta_sql.dart';
import 'sqlite_preparadas.dart';

class VentanaBusqueda {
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
