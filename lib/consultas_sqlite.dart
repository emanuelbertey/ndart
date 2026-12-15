/// Consultas de eventos con filtros, todo en SQL: eventos,
/// textos JSON armados por SQLite e ids por tandas, con pista
/// `more` de NIP-67 sin contar todo.
///
/// Filtered event queries, all in SQL: events, JSON texts
/// assembled by SQLite and ids in batches, with the NIP-67
/// `more` hint without counting everything.
library;

import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'busqueda.dart';
import 'config_relay.dart';
import 'consulta_sql.dart';
import 'evento.dart';
import 'fila_evento.dart';
import 'filtro.dart';
import 'limites.dart' show tandaPurgaExpirados;
import 'portones_sqlite.dart';
import 'sqlite_preparadas.dart';
import 'tag_conductor.dart';
import 'ventana_busqueda.dart';

/// Runs filtered event queries against the SQLite store.
///
/// Each filter becomes one indexed SELECT with its own limit;
/// results are deduplicated across filters and ordered by
/// created_at descending, then id ascending. Private events
/// (NIP-04/17) and hidden groups are gated in SQL, expired
/// events (NIP-40) are purged before serving, and the NIP-67
/// `more` hint is derived from one extra row per filter
/// instead of counting every match.
class ConsultasSqlite {
  /// Creates the query helper over the prepared statements,
  /// the privacy/group gates, the search window and the
  /// expired-event purge callback. [config] defaults to the
  /// relay configuration currently in effect.
  ConsultasSqlite(
      this._preparadas, this._portones, this._ventana, this._purgarExpirados,
      [ConfigRelay? config])
      : config = config ?? ConfigRelay.actual;

  /// Config: [limits] max_limit sale de relay.toml.
  ///
  /// Relay configuration; its max limit caps every filter,
  /// even when the client asks for no limit.
  final ConfigRelay config;

  final SentenciasPreparadas _preparadas;
  final PortonesSqlite _portones;
  final VentanaBusqueda _ventana;
  final int Function([int?, int?]) _purgarExpirados;

  /// Consulta con filtros, todo en SQL: una SELECT indexada por
  /// filtro con su propio limit (NIP-01), dedupe entre filtros y
  /// orden final created_at DESC, id ASC. Las tumbas NIP-09 ya
  /// borraron el evento y bloquean re-guardarlo; la expiración
  /// NIP-40 se purga antes de servir.
  ///
  /// Queries with [filtros], all in SQL: one indexed SELECT
  /// per filter with its own limit (NIP-01), deduplication
  /// across filters and a final order of created_at
  /// descending, id ascending. NIP-09 tombstones already
  /// deleted the event and block storing it again; NIP-40
  /// expiration is purged before serving. [autenticados]
  /// holds the authenticated pubkeys allowed to see private
  /// events; [ocultarGrupos] and [ocultarMetadatosGrupos]
  /// hide the named groups and their metadata.
  List<Evento> consultar(List<Filtro> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      consultarConMas(filtros,
              autenticados: autenticados,
              ocultarGrupos: ocultarGrupos,
              ocultarMetadatosGrupos: ocultarMetadatosGrupos)
          .eventos;

  /// Como [consultar], pero además dice si quedó algo sin enviar
  /// (pista `more` de NIP-67) sin contar todo lo que matchea:
  /// cada filtro pide `limite + 1` filas y la fila extra prueba
  /// que hay más. Antes el handler hacía un COUNT(*) sobre
  /// todas las coincidencias en cada REQ — 7,5 ms con 60.000
  /// kind 1 aunque el limit fuera 1 (banco/bench_req_count.py).
  /// `hayMas` es null solo cuando no se puede saber sin contar:
  /// la fila extra ya vino por otro filtro (solape) o algún
  /// filtro trae `limit: 0` (no se pide nada pero puede haber);
  /// ahí el handler cae al conteo exacto de [contar].
  ///
  /// Like [consultar], but also reports whether anything was
  /// left unsent (the NIP-67 `more` hint) without counting
  /// every match: each filter asks for `limit + 1` rows and
  /// the extra row proves there is more. `hayMas` is null
  /// only when it cannot be known without counting: the extra
  /// row already came through another filter (overlap), or
  /// some filter carries `limit: 0` (nothing is asked for,
  /// but matches may exist); then the handler falls back to
  /// an exact count.
  ({List<Evento> eventos, bool? hayMas}) consultarConMas(List<Filtro> filtros,
          {Set<String> autenticados = const {},
          Set<String> ocultarGrupos = const {},
          Set<String> ocultarMetadatosGrupos = const {}}) =>
      _consultarConMas(filtros,
          columnas: 'events.*',
          desdeFila: eventoDesdeFila,
          idDe: (e) => e.id,
          fechaDe: (e) => e.createdAt,
          autenticados: autenticados,
          ocultarGrupos: ocultarGrupos,
          ocultarMetadatosGrupos: ocultarMetadatosGrupos);

  /// Como [consultarConMas] pero devuelve el JSON de cada evento
  /// ya armado por SQLite (`json_object` + `json(tags)`: los tags
  /// se guardan como texto JSON y se empotran sin parsear). El
  /// handler REQ lo manda tal cual; antes cada fila pagaba
  /// `jsonDecode(tags)` + `Evento` + `aJson` + `jsonEncode` en el
  /// isolate principal. Medido A/B con banco/bench_req_json.py
  /// (60.000 kind 1 con tags, usuario Python por WS, mediana de
  /// 15): REQ limit=1000 31,2/32,3 ms antes → 23,0/25,3 ms
  /// ahora; limit=100 3,12 → 2,69 ms.
  ///
  /// Like [consultarConMas] but returns each event's JSON
  /// already assembled by SQLite (`json_object` plus
  /// `json(tags)`: tags are stored as JSON text and embedded
  /// without parsing). The REQ handler sends it as is,
  /// skipping the decode/rebuild/encode round trip per row.
  ({List<String> textos, bool? hayMas}) consultarTextosConMas(
      List<Filtro> filtros,
      {Set<String> autenticados = const {},
      Set<String> ocultarGrupos = const {},
      Set<String> ocultarMetadatosGrupos = const {}}) {
    final r = _consultarConMas<(String, int, String)>(filtros,
        columnas: "events.id, events.created_at, "
            "json_object('id', events.id, "
            "'pubkey', events.pubkey, 'created_at', events.created_at, "
            "'kind', events.kind, 'tags', json(events.tags), "
            "'content', events.content, 'sig', events.sig) AS texto",
        desdeFila: (f) =>
            (f['id'] as String, f['created_at'] as int, f['texto'] as String),
        idDe: (e) => e.$1,
        fechaDe: (e) => e.$2,
        autenticados: autenticados,
        ocultarGrupos: ocultarGrupos,
        ocultarMetadatosGrupos: ocultarMetadatosGrupos);
    return (textos: [for (final e in r.eventos) e.$3], hayMas: r.hayMas);
  }

  /// Como [consultarTextosConMas] pero solo los ids, en el mismo
  /// orden y con la misma pista: el handler REQ trae los textos
  /// por tandas con [textosPorIds] entre drenajes de la cola de
  /// salida, en vez de materializar todo el resultado antes de
  /// mandar. Un REQ limit=1000 sobre eventos de 90 KB retenía
  /// ~90 MB de textos mientras el cliente no leía (RSS +111 MB
  /// medido con banco/bench_req_memoria.py), aunque la cola de
  /// salida estuviera acotada; con ids + una tanda, lo retenido
  /// es la tanda y la cola. Sin tamaño por evento a propósito:
  /// `length(content)` obligaba a leer cada fila y rompía el
  /// index-only de (kind, created_at, id); el handler adapta la
  /// tanda según los bytes reales de la anterior.
  ///
  /// Like [consultarTextosConMas] but only the ids, in the
  /// same order and with the same hint: the REQ handler
  /// fetches the texts in batches with [textosPorIds]
  /// between drains of the output queue, instead of
  /// materializing the whole result before sending, so a
  /// large result does not sit in memory while the client
  /// is not reading.
  ({List<String> ids, bool? hayMas}) consultarIdsConMas(List<Filtro> filtros,
      {Set<String> autenticados = const {},
      Set<String> ocultarGrupos = const {},
      Set<String> ocultarMetadatosGrupos = const {}}) {
    final r = _consultarConMas<(String, int)>(filtros,
        columnas: 'events.id, events.created_at',
        desdeFila: (f) => (f['id'] as String, f['created_at'] as int),
        idDe: (e) => e.$1,
        fechaDe: (e) => e.$2,
        autenticados: autenticados,
        ocultarGrupos: ocultarGrupos,
        ocultarMetadatosGrupos: ocultarMetadatosGrupos);
    return (ids: [for (final e in r.eventos) e.$1], hayMas: r.hayMas);
  }

  /// JSON de cada evento de [ids] (mismo `json_object` que
  /// [consultarTextosConMas]), por id: el handler pide una tanda
  /// por vez y manda en el orden de [consultarIdsConMas]. Un id
  /// borrado entre la consulta y la tanda simplemente no viene.
  ///
  /// JSON text of each event in [ids] (the same `json_object`
  /// as [consultarTextosConMas]), keyed by id: the handler
  /// asks for one batch at a time and sends in the order of
  /// [consultarIdsConMas]. An id deleted — or expired
  /// (NIP-40) — between the query and the batch simply does
  /// not come back.
  Map<String, String> textosPorIds(List<String> ids) =>
      _jsonPorIds(ids, blob: false);

  /// Como [textosPorIds] pero el JSON de cada evento en bytes
  /// UTF-8 ya hechos por SQLite (`CAST(... AS BLOB)`): es el
  /// camino del handler REQ, que manda bytes. Con texto, cada
  /// evento pagaba tres pasadas en el hilo principal —
  /// materializar el String desde SQLite, concatenarlo con el
  /// prefijo `["EVENT",subId,` y codificarlo a UTF-8 en la
  /// cola de salida — para llegar a los mismos bytes que
  /// SQLite ya tenía en UTF-8. Medido con
  /// banco/bench_req_bytes.py (20.000 kind 1 de ~1,2 KB con
  /// unicode, usuario Python por WS leyendo frames crudos,
  /// mediana de 11): REQ limit=1000 36,3-37,2 ms con texto,
  /// 22,7-23,9 ms con blob; limit=100 3,7-3,8 → 2,4-3,0 ms.
  /// El tramo de servir solo, A/B interleaved en un proceso
  /// Dart sobre los mismos 1.000 eventos: 20,4 → 7,5 ms.
  ///
  /// Like [textosPorIds] but each event's JSON as UTF-8 bytes
  /// already built by SQLite (`CAST(... AS BLOB)`): this is
  /// the REQ handler path, which sends bytes. With text, every
  /// event paid three passes on the main thread — materialize
  /// the String out of SQLite, concatenate it with the
  /// `["EVENT",subId,` prefix and UTF-8 encode it in the
  /// output queue — to reach the same bytes SQLite already
  /// held in UTF-8.
  Map<String, Uint8List> bytesPorIds(List<String> ids) =>
      _jsonPorIds(ids, blob: true);

  Map<String, T> _jsonPorIds<T>(List<String> ids, {required bool blob}) {
    if (ids.isEmpty) return const {};
    final marcas = List.filled(ids.length, '?').join(', ');
    const jsonEvento = "json_object('id', events.id, "
        "'pubkey', events.pubkey, 'created_at', events.created_at, "
        "'kind', events.kind, 'tags', json(events.tags), "
        "'content', events.content, 'sig', events.sig)";
    final filas = _preparadas.selectPreparada(
        'SELECT events.id AS id, '
        '${blob ? 'CAST($jsonEvento AS BLOB)' : jsonEvento} AS texto '
        'FROM events WHERE events.id IN ($marcas) '
        'AND (events.expiration IS NULL OR events.expiration >= ?)',
        [...ids, DateTime.now().millisecondsSinceEpoch ~/ 1000]);
    return {for (final f in filas) f['id'] as String: f['texto'] as T};
  }

  ({List<T> eventos, bool? hayMas}) _consultarConMas<T>(List<Filtro> filtros,
      {required String columnas,
      required T Function(Row) desdeFila,
      required String Function(T) idDe,
      required int Function(T) fechaDe,
      Set<String> autenticados = const {},
      Set<String> ocultarGrupos = const {},
      Set<String> ocultarMetadatosGrupos = const {}}) {
    // NIP-40: una tanda de purga por consulta; lo vencido que
    // quede no se sirve igual, el WHERE filtra la expiración
    // (consulta_sql.dart, limites.dart tandaPurgaExpirados).
    _purgarExpirados(null, tandaPurgaExpirados);
    final vistos = <String>{};
    final salida = <T>[];
    final extras = <String>{};
    var incierto = false;
    for (final filtro in filtros) {
      if (filtro.limit != null && filtro.limit! <= 0) {
        incierto = true;
        continue;
      }
      // Tope propio aunque el cliente no pida limit (limites.dart).
      final limite = filtro.limit == null || filtro.limit! > config.maxLimit
          ? config.maxLimit
          : filtro.limit!;
      final consulta = filtroASql(filtro);
      // NIP-04/17: kind 4 solo a autor/destinatario auth y
      // kind 1059 solo a su destinatario autenticado (tag p);
      // a nadie más, ni en filtros amplios.
      final (porton, paramsPorton) = _portones.portonPrivados(autenticados);
      final (portonG, paramsG) =
          _portones.portonGrupos(ocultarGrupos, ocultarMetadatosGrupos);
      // NIP-50: con búsqueda manda la relevancia; sin ella, fecha
      // sola, para que el ORDER BY salga del índice y el LIMIT
      // corte sin ordenar todo lo que matchea (consulta_sql.dart).
      // Con términos indexables el JOIN al FTS trae los
      // candidatos por el índice de trigramas y ordena por
      // bm25; con solo términos cortos queda la expresión de
      // apariciones sobre el escaneo, como antes.
      final matchFts = consulta.matchFts;
      // Letras de tag sin search: maneja el índice
      // (name, value, created_at DESC, event_id) de event_tags
      // y el orden sale de ahí, cortando en el LIMIT
      // (consulta_sql.dart). Las cotas since/until se repiten
      // sobre event_tags.created_at para que el rango del
      // índice las use: sin la de until, un until viejo
      // caminaba todas las coincidencias nuevas probando el
      // evento (43 ms de SQL con 30.000 #t contra 0,07 con la
      // cota). El resto de condiciones (kinds, authors,
      // portones) filtra sobre la fila probada; si otra
      // condición es mucho más selectiva, el planificador puede
      // manejar desde ella igual, porque es un JOIN común.
      // Con varios valores va una rama por valor (abajo): cada
      // una corta en limite+1 caminando su rango, en vez de
      // materializar todos los ids de todos los valores con el
      // `IN` del where — #t [tema, otro] con 30.000
      // coincidencias cada uno y limit=50 tardaba 735 ms por
      // WebSocket, x10 valores 825 ms
      // (banco/bench_tag_valores.py). Con varias letras
      // maneja la más rara (tag_conductor.dart) y las demás
      // se prueban por PK (tag_conductor.dart): `#t + #p` materializaba
      // los ids de ambas letras (98-333 ms por WebSocket con
      // 60.000 eventos, banco/bench_tag_letras.py). El tope
      // de valores de la conductora y el de parámetros
      // totales (cada rama repite el resto de la consulta:
      // authors/portones/otras letras grandes por rama
      // pasarían el límite de variables de SQLite) dejan el
      // `IN` de siempre para filtros desmesurados.
      final conductora =
          consulta.terminos.isEmpty && consulta.tagLetras.isNotEmpty
              ? letraConductora(_preparadas, consulta.tagLetras)
              : null;
      final valoresTag = conductora?.$2 ?? const <String>[];
      final otras = conductora == null
          ? null
          : pruebanOtrasLetras(consulta.tagLetras, conductora);
      final paramsPorRama = consulta.paramsSinTags.length +
          (otras?.paramsJoins.length ?? 0) +
          (otras?.paramsDonde.length ?? 0) +
          paramsPorton.length +
          paramsG.length +
          4;
      final porRamas =
          conductora != null && valoresTag.length * paramsPorRama <= 30000;
      // Tag común pero resto del filtro raro/vacío (kinds[7]
      // sin ese tag, autor con pocos eventos): caminar el tag
      // probaba el resto sobre sus 30.000 filas (39,5-77,7 ms
      // por WebSocket devolviendo cero, banco/
      // bench_tag_resto.py). Si el resto estimado por conteo
      // acotado es más raro que la conductora, maneja events
      // por su índice y el tag se prueba por PK, ordenando
      // solo los candidatos (topeConteoResto como mucho).
      final porResto = porRamas &&
          restoMasRaroQueTag(
              _preparadas, filtro, conductora, porton, paramsPorton);
      // Sin tags ni search, varios kinds van por ramas igual
      // que los valores de tag (consulta_sql.dart, kindsRamas):
      // cada rama camina (kind, created_at DESC, id) y corta en
      // limite+1, en vez de escanear idx_events_created
      // probando el kind fila por fila cuando los kinds pedidos
      // son viejos/escasos entre lo nuevo. Con tags manda la
      // conductora de arriba (el kind se prueba sobre la fila
      // del tag) y con search la ventana/FTS. Mismo tope de
      // parámetros totales que las ramas de tag.
      // Varios authors sin tags ni search: la consulta plana
      // con INDEXED BY al índice de pubkey (abajo), no ramas
      // por author ni por kind. El `pubkey IN (?, ...)` con
      // ese índice ya corta por author en el LIMIT (SQLite
      // entra por cada valor y el temp B-tree de orden solo
      // junta limite+1 por author: x100 authors prolíficos
      // 0,41 ms de SQL), pero sin forzar, con x500 el
      // planificador flipa a escanear idx_events_created
      // probando el pubkey fila por fila — 58 ms de SQL
      // devolviendo 51 filas, contra 2,45 forzando el índice
      // (banco/bench_authors_valores.py). Ramas UNION ALL por
      // author salían peores (11,5 ms a x100: materializan
      // limite+1 filas por author y ordenan el total). Con
      // kinds varios manda esto sobre las ramas de kinds:
      // cada author prueba el kind sobre sus filas recientes,
      // en vez de caminar lo nuevo de otros probando el
      // pubkey. El costo aceptado: un until muy viejo ya no
      // entra por idx_events_created (x500: 0,40 -> 2,45 ms),
      // acotado por la cantidad de authors.
      final authorsPorIndice = !porRamas &&
          consulta.terminos.isEmpty &&
          consulta.tagLetras.isEmpty &&
          consulta.authorsExactos &&
          (filtro.authors?.length ?? 0) >= 2;
      final porRamasKinds = !porRamas &&
          !authorsPorIndice &&
          consulta.terminos.isEmpty &&
          consulta.tagLetras.isEmpty &&
          consulta.kindsRamas.isNotEmpty &&
          consulta.kindsRamas.length *
                  (consulta.paramsSinKinds.length +
                      paramsPorton.length +
                      paramsG.length +
                      2) <=
              30000;
      // Con otra letra de un valor, el JOIN contra su PK va
      // entre la conductora y events con el orden fijado por
      // CROSS JOIN (tag_conductor.dart): caminar la
      // conductora, probar la otra letra y buscar el evento
      // solo si cumple. Sin ese JOIN queda el JOIN común y
      // el planificador elige desde dónde manejar.
      final desde = matchFts != null
          ? 'events JOIN events_fts ON events_fts.rowid = events.rowid'
          : porRamas && otras!.joins.isNotEmpty
              ? 'event_tags${otras.joins} '
                  'CROSS JOIN events ON events.id = event_tags.event_id'
              : porRamas
                  ? 'events JOIN event_tags '
                      'ON event_tags.event_id = events.id'
                  : authorsPorIndice
                      ? 'events INDEXED BY idx_events_pubkey_created'
                      : 'events';
      final orden = matchFts != null
          ? 'bm25(events_fts) ASC, events.created_at DESC, events.id ASC'
          : porRamas
              ? 'event_tags.created_at DESC, event_tags.event_id ASC'
              : consulta.relevancia == null
                  ? 'created_at DESC, id ASC'
                  : '(${consulta.relevancia}) DESC, created_at DESC, id ASC';
      final donde = !porRamas
          ? consulta.where
          : '${consulta.whereSinTags} AND event_tags.name = ? '
              'AND event_tags.value = ?'
              '${filtro.since == null ? '' : ' AND event_tags.created_at >= ?'}'
              '${filtro.until == null ? '' : ' AND event_tags.created_at <= ?'}'
              ' AND ${otras!.donde}';
      List<Object?> paramsRama(String valor) => [
            // Los parámetros del FROM (JOIN de otras letras)
            // van antes que los del WHERE en el texto SQL.
            ...otras!.paramsJoins,
            ...consulta.paramsSinTags,
            conductora!.$1,
            valor,
            if (filtro.since != null) filtro.since,
            if (filtro.until != null) filtro.until,
            ...otras.paramsDonde,
            ...paramsPorton,
            ...paramsG,
            limite + 1,
          ];
      // Con `search`, primero la ventana reciente acotada; la
      // exacta de abajo queda para término raro/viejo, donde
      // rankear todo es barato (ver _filasVentanaBusqueda).
      // Tag con varios valores: una rama por valor unidas con
      // UNION ALL; un evento con dos de los valores viene en
      // dos ramas y el GROUP BY id de afuera lo deja una vez
      // (las filas duplicadas son idénticas), ordenando y
      // cortando en limite+1 únicos — alcanza con limite+1 por
      // rama porque los limite+1 primeros del total están entre
      // los limite+1 primeros de su valor. Así la pista
      // `hayMas` de abajo sigue valiendo tal cual.
      final filas = (consulta.terminos.isEmpty
              ? null
              : _ventana.filasVentanaBusqueda(
                  columnas: columnas,
                  consulta: consulta,
                  porton: porton,
                  paramsPorton: paramsPorton,
                  portonG: portonG,
                  paramsG: paramsG,
                  limite: limite,
                )) ??
          (porResto
              ? _preparadas.selectPreparada(
                  // CROSS JOIN: events primero, para que entre
                  // por el índice del resto (kind/pubkey/PK) y
                  // pruebe la conductora por su PK; las demás
                  // letras igual que caminando el tag. Un
                  // evento con dos valores de la conductora
                  // viene dos veces: GROUP BY id lo deja una,
                  // ordenando solo los candidatos del resto.
                  'SELECT * FROM (SELECT $columnas FROM events '
                  'CROSS JOIN event_tags '
                  'ON event_tags.event_id = events.id '
                  'AND event_tags.name = ? AND event_tags.value IN '
                  '(${List.filled(valoresTag.length, '?').join(', ')})'
                  '${otras!.joins} '
                  'WHERE ${consulta.whereSinTags} AND ${otras.donde} '
                  'AND $porton AND $portonG) '
                  'GROUP BY id ORDER BY created_at DESC, id ASC LIMIT ?',
                  [
                    conductora.$1,
                    ...valoresTag,
                    ...otras.paramsJoins,
                    ...consulta.paramsSinTags,
                    ...otras.paramsDonde,
                    ...paramsPorton,
                    ...paramsG,
                    limite + 1,
                  ],
                )
              : porRamasKinds
                  ? _preparadas.selectPreparada(
                      'SELECT * FROM (${[
                        for (final _ in consulta.kindsRamas)
                          'SELECT * FROM (SELECT $columnas FROM events '
                              'WHERE ${consulta.whereSinKinds} AND kind = ? '
                              'AND $porton AND $portonG '
                              'ORDER BY created_at DESC, id ASC LIMIT ?)',
                      ].join(' UNION ALL ')}) '
                      'GROUP BY id ORDER BY created_at DESC, id ASC LIMIT ?',
                      [
                        for (final kind in consulta.kindsRamas) ...[
                          ...consulta.paramsSinKinds,
                          kind,
                          ...paramsPorton,
                          ...paramsG,
                          limite + 1,
                        ],
                        limite + 1,
                      ],
                    )
                  : porRamas && valoresTag.length > 1
                      ? _preparadas.selectPreparada(
                          'SELECT * FROM (${[
                            for (final _ in valoresTag)
                              'SELECT * FROM (SELECT $columnas FROM $desde '
                                  'WHERE $donde AND $porton AND $portonG '
                                  'ORDER BY $orden LIMIT ?)',
                          ].join(' UNION ALL ')}) '
                          'GROUP BY id ORDER BY created_at DESC, id ASC LIMIT ?',
                          [
                            for (final valor in valoresTag)
                              ...paramsRama(valor),
                            limite + 1,
                          ],
                        )
                      : _preparadas.selectPreparada(
                          'SELECT $columnas FROM $desde WHERE $donde AND $porton '
                          'AND $portonG '
                          '${matchFts == null ? '' : 'AND events_fts MATCH ? '}'
                          'ORDER BY $orden LIMIT ?',
                          porRamas
                              ? paramsRama(valoresTag.single)
                              : [
                                  ...consulta.params,
                                  ...paramsPorton,
                                  ...paramsG,
                                  if (matchFts != null) matchFts,
                                  if (matchFts == null)
                                    ...consulta.paramsRelevancia,
                                  limite + 1,
                                ],
                        ));
      for (final f in filas.take(limite)) {
        final e = desdeFila(f);
        if (vistos.add(idDe(e))) salida.add(e);
      }
      if (filas.length > limite) extras.add(filas[limite]['id'] as String);
    }
    if (!filtros.any((f) => terminosBusqueda(f.search).isNotEmpty)) {
      salida.sort((a, b) {
        final c = fechaDe(b).compareTo(fechaDe(a));
        return c != 0 ? c : idDe(a).compareTo(idDe(b));
      });
    }
    final bool? hayMas;
    if (extras.any((id) => !vistos.contains(id))) {
      hayMas = true;
    } else if (extras.isNotEmpty || incierto) {
      hayMas = null;
    } else {
      hayMas = false;
    }
    return (eventos: salida, hayMas: hayMas);
  }
}
