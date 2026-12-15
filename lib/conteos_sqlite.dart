/// Conteos exactos NIP-45 con cache por generación de la
/// base, pista `auth` de NIP-67 y registros para negentropy
/// NIP-77.
///
/// Exact NIP-45 counts with a cache keyed by the database
/// generation, the NIP-67 `auth` hint and records for
/// NIP-77 negentropy.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'cache_lru.dart';
import 'consulta_sql.dart';
import 'filtro.dart';
import 'limites.dart' show tandaPurgaExpirados;
import 'portones_sqlite.dart';
import 'config_relay.dart';
import 'sqlite_preparadas.dart';
import 'tag_conductor.dart';

/// Exact counts and existence checks over the stored events:
/// NIP-45 COUNT, the NIP-67 `auth` hint and the
/// (created_at, id) records NIP-77 negentropy reconciles.
/// Results respect the same privacy gates as regular queries:
/// private kinds are only visible to their authenticated
/// owners and private NIP-29 groups stay hidden.
class ConteosSqlite {
  /// Creates the counter over the shared database, prepared
  /// statements and privacy gates; [config] defaults to the
  /// relay-wide configuration.
  ConteosSqlite(
      this._db, this._preparadas, this._portones, this._purgarExpirados,
      [ConfigRelay? config])
      : config = config ?? ConfigRelay.actual;

  /// Config: [cache] conteos_mb es el presupuesto propio de
  /// este cache, con desalojo LRU por bytes estimados.
  ///
  /// The relay configuration; its count-cache budget
  /// (conteos_mb) bounds this cache, with LRU eviction by
  /// estimated bytes.
  final ConfigRelay config;

  late final _conteosCache = CacheLruBytes<String, (int, int, int)>(
    presupuestoBytes: config.bytesConteos,
    // Clave (consulta traducida) + 3 enteros + overhead.
    estimarBytes: (clave, _) => clave.length + 64,
  );

  final Database _db;
  final SentenciasPreparadas _preparadas;
  final PortonesSqlite _portones;
  final int Function([int?, int?]) _purgarExpirados;

  // Cache de conteos exactos por (consulta, portones, grupos
  // ocultos), válida solo mientras la base no cambió: la
  // generación es (total_changes, data_version) de SQLite.
  // total_changes cuenta toda escritura de esta conexión
  // (guardar, borrado, vanish, RPC NIP-86, grupo NIP-29, purga
  // NIP-40, triggers FTS y hasta la tabla temporal de grupos
  // ocultos, que por eso se materializa antes de leerla) y
  // data_version cambia si escribió otra conexión sobre la
  // misma base. Cualquier escritura invalida todo sin tener
  // que acordarse en cada camino que toca `events`; una
  // escritura que no afecta el conteo solo cuesta un miss.
  // Acotada por su presupuesto MB (conteos_mb) con desalojo
  // LRU por bytes: variar filtros no la hace crecer.

  /// NIP-45: cuántos eventos matchean los filtros, OR entre
  /// filtros sin duplicar (una sola SELECT con los WHERE de
  /// consulta_sql.dart unidos por OR). Exacto, no aproximado.
  /// El `limit` del filtro no recorta el conteo: en NIP-01 acota
  /// cuántos eventos se devuelven, y acá no se devuelve ninguno;
  /// contar seguidores/reacciones pide el total. Lo expirado
  /// (NIP-40) se purga antes, igual que en [consultar].
  ///
  /// Repetir el mismo conteo sin escrituras en el medio sale de
  /// [_conteosCache]: el COUNT amplio escanea el índice entero
  /// en cada pedido y es repetible 20 veces/s por conexión
  /// (200.000 kind 1 sembrados, usuario Python por WS,
  /// banco/bench_count_cache.py: kinds[1] 83 ms, authors 302 ms
  /// y todo 93 ms de mediana por COUNT idéntico). La pista
  /// `more` de NIP-67 que cae a este conteo exacto (solape o
  /// limit: 0) usa el mismo cache.
  ///
  /// NIP-45: how many stored events match [filtros] (OR
  /// between filters, without duplicates). The count is exact,
  /// never approximated, and a filter's `limit` does not cap
  /// it: the limit bounds how many events are returned, and
  /// here none are. Expired events (NIP-40) are purged first.
  /// [autenticados] are the pubkeys authenticated on the
  /// connection, whose private events may be counted;
  /// [ocultarGrupos] and [ocultarMetadatosGrupos] are the
  /// private NIP-29 groups to hide. Repeating the same count
  /// with no writes in between is served from a cache that any
  /// database write invalidates.
  int contar(List<Filtro> filtros,
      {Set<String> autenticados = const {},
      Set<String> ocultarGrupos = const {},
      Set<String> ocultarMetadatosGrupos = const {}}) {
    // Una tanda de purga; el conteo filtra la expiración en
    // SQL igual (consulta_sql.dart).
    _purgarExpirados(null, tandaPurgaExpirados);
    if (filtros.isEmpty) return 0;
    final consultas = [for (final f in filtros) filtroASql(f)];
    final (where, params) = dondeOConsultas(consultas);
    final (porton, paramsPorton) = _portones.portonPrivados(autenticados);
    final (portonG, paramsG) =
        _portones.portonGrupos(ocultarGrupos, ocultarMetadatosGrupos);
    // La clave es la consulta ya traducida (where + params +
    // portones): dos filtros que traducen igual cuentan igual,
    // y los grupos ocultos van explícitos porque viajan por la
    // tabla temporal, no por params.
    final clave = jsonEncode([
      where,
      params,
      porton,
      paramsPorton,
      portonG,
      ocultarGrupos.toList()..sort(),
      ocultarMetadatosGrupos.toList()..sort(),
    ]);
    final cambios = _preparadas.selectPreparada(
        'SELECT total_changes() AS t', const []).first['t'] as int;
    final version = _preparadas
        .selectPreparada('PRAGMA data_version', const [])
        .first
        .values
        .first as int;
    final cacheado = _conteosCache[clave];
    if (cacheado != null && cacheado.$1 == cambios && cacheado.$2 == version) {
      return cacheado.$3;
    }
    final (donde, paramsDonde, ramas) =
        _dondeFiltros(filtros, consultas, porton, paramsPorton);
    // Con todos los filtros por resto, una rama UNION por
    // filtro: el OR entre ramas hacía escanear la tabla
    // probando cada rama por fila (10 filtros kinds[7] + #t
    // común: 26,2 ms devolviendo cero), mientras cada rama
    // sola entra por el índice de su resto y UNION deduplica
    // los ids entre filtros. Con algún filtro denso queda el
    // OR de siempre: UNION materializaría sus ids.
    final conteo = ramas == null
        ? _preparadas.selectPreparada(
            'SELECT COUNT(*) AS c FROM events '
            'WHERE ($donde) AND $porton AND $portonG',
            [
                ...paramsDonde,
                ...paramsPorton,
                ...paramsG,
              ]).first['c'] as int
        : _preparadas.selectPreparada(
            'SELECT COUNT(*) AS c FROM (${[
              for (final rama in ramas)
                'SELECT id FROM events WHERE (${rama.$1}) '
                    'AND $porton AND $portonG',
            ].join(' UNION ')})',
            [
                for (final rama in ramas) ...[
                  ...rama.$2,
                  ...paramsPorton,
                  ...paramsG,
                ],
              ]).first['c'] as int;
    _conteosCache.guardar(clave, (cambios, version, conteo));
    return conteo;
  }

  /// Donde OR de varios filtros para [contar] y la pista
  /// `auth` multifiltro: cada filtro usa su [_dondePorResto]
  /// si le conviene y si no su where de siempre con el
  /// prefiltro FTS (como dondeOConsultas, portones_sqlite.dart).
  /// Antes [_dondePorResto] solo aplicaba con un solo filtro y
  /// con 2..10 cada rama materializaba los ids de su tag:
  /// COUNT de 10 filtros kinds[7] + #t v0..v9 (cada valor en
  /// 30.000 de 60.000 kind 1) tardaba 743,9 ms por WebSocket
  /// devolviendo cero, y con 2 filtros 151,4 ms, variando
  /// `since` para esquivar el cache (banco/
  /// bench_count_filtros_tag_resto.py).
  ///
  /// OR condition over several filters for [contar] and the
  /// multi-filter `auth` hint: each filter uses its
  /// [_dondePorResto] when that pays off, otherwise its usual
  /// where with the FTS prefilter. Before, [_dondePorResto]
  /// only applied to a single filter and with 2..10 filters
  /// every branch materialized its tag ids.
  /// El tercer valor son las ramas por resto cuando TODOS los
  /// filtros van por resto (para contar por UNION, ver
  /// [contar]); null si alguno va por el where de siempre.
  ///
  /// The third value holds the per-filter rest branches when
  /// EVERY filter goes by rest (to count by UNION, see
  /// [contar]); null when any filter uses its usual where.
  (String, List<Object?>, List<(String, List<Object?>)>?) _dondeFiltros(
      List<Filtro> filtros,
      List<ConsultaSql> consultas,
      String porton,
      List<Object?> paramsPorton) {
    final partes = <String>[];
    final params = <Object?>[];
    final ramas = <(String, List<Object?>)>[];
    var todasPorResto = true;
    for (var i = 0; i < filtros.length; i++) {
      final porResto =
          _dondePorResto(filtros[i], consultas[i], porton, paramsPorton);
      if (porResto != null) {
        partes.add('(${porResto.$1})');
        params.addAll(porResto.$2);
        ramas.add(porResto);
      } else if (consultas[i].matchFts == null) {
        todasPorResto = false;
        partes.add('(${consultas[i].where})');
        params.addAll(consultas[i].params);
      } else {
        todasPorResto = false;
        partes.add('(${consultas[i].where} AND events.rowid IN '
            '(SELECT rowid FROM events_fts WHERE events_fts MATCH ?))');
        params
          ..addAll(consultas[i].params)
          ..add(consultas[i].matchFts);
      }
    }
    return (partes.join(' OR '), params, todasPorResto ? ramas : null);
  }

  /// Condición alternativa para un filtro con letras de
  /// tag y resto (kinds/authors/ids) más raro que la letra
  /// conductora, o null si no conviene: maneja `events` por el
  /// índice del resto y cada letra se prueba por PK con
  /// EXISTS, en vez del `id IN (SELECT ...)` del where, que
  /// materializa todos los ids del tag aunque el resultado sea
  /// vacío. El REQ ya elegía lado así (tag_conductor.dart,
  /// banco/bench_tag_resto.py), pero COUNT y registros
  /// (NEG-OPEN) no: con 60.000 kind 1 y #t tema en 30.000,
  /// COUNT kinds[7] + #t tardaba 70,4 ms por WebSocket
  /// devolviendo cero, authors con 30 eventos + #t 33,1-33,8 y
  /// #t [tema, otro] + kinds[7] 143,7 (variando `since` para
  /// esquivar el cache de conteos; banco/
  /// bench_count_tag_resto.py). EXISTS y no JOIN: un evento
  /// con dos valores aceptados no se duplica, así COUNT no
  /// necesita DISTINCT ni registros GROUP BY (el GROUP BY
  /// además hacía escanear la PK entera en registros). Con
  /// `search` no se usa: el prefiltro FTS va en el where de
  /// siempre. El caso denso (resto también común) queda con
  /// el where de siempre, que ya toca solo coincidencias.
  (String, List<Object?>)? _dondePorResto(Filtro filtro, ConsultaSql consulta,
      String porton, List<Object?> paramsPorton) {
    if (consulta.terminos.isNotEmpty || consulta.tagLetras.isEmpty) {
      return null;
    }
    final conductora = letraConductora(_preparadas, consulta.tagLetras);
    if (conductora == null ||
        !restoMasRaroQueTag(
            _preparadas, filtro, conductora, porton, paramsPorton)) {
      return null;
    }
    final cond = [consulta.whereSinTags];
    final params = [...consulta.paramsSinTags];
    for (final letra in consulta.tagLetras) {
      cond.add('EXISTS (SELECT 1 FROM event_tags WHERE '
          'event_tags.event_id = events.id AND event_tags.name = ? '
          'AND event_tags.value IN '
          '(${List.filled(letra.$2.length, '?').join(', ')}))');
      params.add(letra.$1);
      params.addAll(letra.$2);
    }
    return (cond.join(' AND '), params);
  }

  /// NIP-67 pista `auth`: ¿hay algún evento que matchee los
  /// filtros y quedó oculto por no estar autenticado (gift
  /// wrap 1059 o grupo privado NIP-29)? Es una
  /// existencia con LIMIT 1 sobre el índice kind/created_at, no
  /// un conteo: antes el handler juntaba TODOS los destinatarios
  /// 1059 de la base y recontaba con un `IN` de ese tamaño en
  /// cada REQ anónimo (medido con banco Python, 20.000 wraps:
  /// REQ kinds[1] limit1 tardaba ~134 ms aunque el filtro ni
  /// podía matchear un 1059).
  ///
  /// NIP-67 `auth` hint: whether any event matches [filtros]
  /// but stayed hidden because the connection is not
  /// authenticated (legacy DM kind 4, gift wrap 1059, app data
  /// 78/30078, drafts, or a private NIP-29 group). It is an
  /// existence check with LIMIT 1, not a count, so an
  /// anonymous REQ can be told that authenticating might
  /// reveal more.
  bool hayOcultosPorAuth(List<Filtro> filtros,
      {Set<String> ocultarGrupos = const {},
      Set<String> ocultarMetadatosGrupos = const {}}) {
    if (filtros.isEmpty) return false;
    final consultas = [for (final f in filtros) filtroASql(f)];
    final (where, params) = dondeOConsultas(consultas);
    final (portonG, paramsG) =
        _portones.portonGrupos(ocultarGrupos, ocultarMetadatosGrupos);
    // Oculto = matchea pero no se sirve anónimo: DM legacy
    // kind 4 (NIP-04), gift wrap 1059,
    // datos de app 78/30078 (NIP-78), borradores 31234/1234/
    // 10013 (NIP-37) o mensaje/metadata de grupo
    // privado (NIP-29); autenticarse podría revelarlo, de ahí la
    // pista. Sin grupos ocultos solo quedan los kinds privados
    // y la condición de kind va primero y sola, sin OR: con el
    // OR el planificador no usaba el índice (kind, created_at)
    // y probaba el filtro contra cada candidato — con search
    // común sobre 60.000 eventos eran ~51 ms de esta pista sola
    // (banco/bench_busqueda.py), contra ~0 sin eventos privados
    // entrando por el índice de kind.
    // Un solo filtro con letras de tag: JOIN contra
    // event_tags en vez del `id IN (SELECT ...)` del where,
    // que materializa todos los ids del tag antes de probar el
    // primer kind — un REQ #t con 30.000 coincidencias y sin
    // kinds (la pista corre porque podría matchear un 1059)
    // pagaba 160-324 ms en esta existencia sola, con la
    // consulta de eventos ya resuelta por el índice de tags
    // (banco/bench_tag_comun.py), con dos valores comunes
    // otros tanto (banco/bench_tag_valores.py) y con dos
    // letras (`#t + #p`) lo suyo (banco/bench_tag_letras.py).
    // Maneja la letra más rara (tag_conductor.dart) y las
    // demás se prueban por PK. Con el JOIN el
    // planificador maneja desde el kind privado probando el
    // tag por PK (value IN con los valores, una sonda por
    // valor y evento privado) o desde el tag, lo que sea más
    // chico, y corta en LIMIT 1. El mismo tope de valores que
    // las ramas de consultas_sqlite.dart: con cientos de
    // valores las sondas por evento privado salen más caras
    // que materializar, y queda el where de siempre.
    final unica = consultas.length == 1 ? consultas.single : null;
    final conductora = unica == null || unica.tagLetras.isEmpty
        ? null
        : letraConductora(_preparadas, unica.tagLetras);
    final porTag = conductora != null;
    final otras = conductora == null
        ? null
        : pruebanOtrasLetras(unica!.tagLetras, conductora);
    final desde = !porTag
        ? 'events'
        : 'events JOIN event_tags ON event_tags.event_id = events.id'
            '${otras!.joins}';
    // Con varios filtros no hay letra conductora que maneje
    // (arriba) y el where OR materializaba los ids de cada
    // tag, igual que en contar: cada filtro con resto raro
    // prueba sus letras por PK (ver _dondeFiltros). La
    // estimación del resto usa el portón anónimo: un filtro
    // kinds[1059] + #t estima cero servibles y entra por el
    // índice de kind probando el tag, que es lo barato acá.
    final (dondeMulti, paramsMulti, _) = consultas.length > 1
        ? _dondeFiltros(filtros, consultas,
            'kind NOT IN (4, 1059, 78, 30078, 31234, 1234, 10013)', const [])
        : (where, params, null);
    final donde = !porTag
        ? '($dondeMulti)'
        : '(${unica!.whereSinTags} AND event_tags.name = ? '
            'AND event_tags.value IN '
            '(${List.filled(conductora.$2.length, '?').join(', ')}) '
            'AND ${otras!.donde})';
    final paramsDonde = !porTag
        ? paramsMulti
        : [
            // Los parámetros del FROM (JOIN de otras letras)
            // van antes que los del WHERE en el texto SQL.
            ...otras!.paramsJoins,
            ...unica!.paramsSinTags,
            conductora.$1,
            ...conductora.$2,
            ...otras.paramsDonde,
          ];
    if (ocultarGrupos.isEmpty && ocultarMetadatosGrupos.isEmpty) {
      // CROSS JOIN: events primero, para que entre por el índice
      // de kind privado y pruebe el tag por PK. Sin fijar el
      // orden, el planificador caminaba las 30.000 coincidencias
      // del tag probando el kind de cada evento, aunque no
      // hubiera ni un evento privado (110 ms del REQ #t en el
      // banco, contra 0,01 ms de SQL entrando por kind).
      // Con authors exactos el planificador entraba por el
      // índice de pubkey y probaba el kind en CADA evento de
      // esos authors antes de concluir que no hay ocultos:
      // el feed de 100 cuentas prolíficas (600 eventos c/u)
      // pagaba esta pista sola ~173 ms de SQL (46,8 ms el REQ
      // entero por WebSocket, banco/bench_authors_valores.py),
      // aunque no hubiera ni un evento privado. INDEXED BY
      // al índice de kind lo deja en 7 búsquedas (0,02 ms);
      // si hay muchos privados, los camina probando el
      // filtro, igual que ya hacía el caso de tags con el
      // CROSS JOIN. Sin authors no se fuerza: con ids manda
      // la PK y con search el FTS del where.
      final indiceKind = unica != null && unica.authorsExactos
          ? ' INDEXED BY idx_events_kind_created'
          : '';
      final desdeKind = !porTag
          ? 'events$indiceKind'
          : 'events$indiceKind CROSS JOIN event_tags '
              'ON event_tags.event_id = events.id${otras!.joins}';
      return _preparadas
          .selectPreparada(
              'SELECT 1 FROM $desdeKind WHERE kind IN '
              '(4, 1059, 78, 30078, 31234, 1234, 10013) '
              'AND $donde LIMIT 1',
              paramsDonde)
          .isNotEmpty;
    }
    return _preparadas.selectPreparada(
        'SELECT 1 FROM $desde WHERE $donde '
        'AND (kind IN (4, 1059, 78, 30078, 31234, 1234, 10013) '
        'OR NOT ($portonG)) LIMIT 1',
        [...paramsDonde, ...paramsG]).isNotEmpty;
  }

  /// Total number of stored events, not counting expired
  /// ones (NIP-40): the count filters expiration in SQL and
  /// one purge batch runs, instead of purging everything
  /// before counting (limites.dart, tandaPurgaExpirados).
  int get cantidad {
    _purgarExpirados(null, tandaPurgaExpirados);
    return _db.select(
        'SELECT COUNT(*) AS c FROM events WHERE expiration IS NULL '
        'OR expiration >= ?',
        [DateTime.now().millisecondsSinceEpoch ~/ 1000]).first['c'] as int;
  }

  /// Registros (created_at, id) que matchean un filtro, para
  /// negentropy NIP-77. [limite] acota la SELECT: el handler pide
  /// tope+1 y rechaza si vino la fila extra, sin cargar el set
  /// entero para recién ahí chequear el tope — medido con
  /// banco/bench_neg_limite.py (400.000 kind 1): cada NEG-OPEN
  /// rechazado tardaba 668 ms de mediana cargando todo, contra
  /// 81 ms con LIMIT 50001, y ese tiempo bloquea el
  /// isolate que atiende a todos los demás clientes.
  ///
  /// The (created_at, id) records matching [filtro], oldest
  /// first, for NIP-77 negentropy. [limite] bounds the query:
  /// the handler asks for cap + 1 and rejects when the extra
  /// row arrives, without loading the whole set first. The
  /// same privacy gates as [contar] apply.
  List<(int, String)> registros(Filtro filtro,
      {required int limite,
      Set<String> autenticados = const {},
      Set<String> ocultarGrupos = const {},
      Set<String> ocultarMetadatosGrupos = const {}}) {
    _purgarExpirados(null, tandaPurgaExpirados);
    final consulta = filtroASql(filtro);
    final (donde, paramsDonde) = dondeOConsultas([consulta]);
    final (porton, params) = _portones.portonPrivados(autenticados);
    final (portonG, paramsG) =
        _portones.portonGrupos(ocultarGrupos, ocultarMetadatosGrupos);
    final porResto = _dondePorResto(filtro, consulta, porton, params);
    return [
      for (final f in _preparadas.selectPreparada(
          'SELECT created_at, id FROM events '
          'WHERE (${porResto?.$1 ?? donde}) '
          'AND $porton AND $portonG ORDER BY created_at ASC, id ASC '
          'LIMIT ?',
          [...(porResto?.$2 ?? paramsDonde), ...params, ...paramsG, limite]))
        (f['created_at'] as int, f['id'] as String),
    ];
  }
}
