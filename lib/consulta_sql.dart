/// Traducción de un [Filtro] NIP-01 a WHERE de SQLite, para que el
/// filtrado lo haga el motor con índices y no Dart escaneando todo.
/// Semántica idéntica a [Filtro.coincide]: prefijos en ids/authors,
/// kinds, since/until inclusivos, tags `#x` por tabla `event_tags`.
///
/// Translation of a NIP-01 [Filtro] into a SQLite WHERE clause, so
/// the engine does the filtering with indexes instead of Dart
/// scanning everything. Semantics identical to [Filtro.coincide]:
/// prefixes on ids/authors, kinds, inclusive since/until, and
/// `#x` tags through the `event_tags` table.
library;

import 'busqueda.dart';
import 'filtro.dart';

/// Tope de valores de una letra de tag para resolverla por
/// ramas (una por valor, consultas_sqlite.dart) o probándola
/// por PK en la pista auth (conteos_sqlite.dart): cada rama
/// repite el resto de la consulta y sus parámetros, así que
/// con cientos de valores el SQL y los parámetros crecen por
/// valor y el camino `IN` de siempre vuelve a convenir (los
/// valores raros en masa ya entraban por índice ahí; lo caro
/// era materializar valores comunes, y seguir 128 hashtags o
/// menciones ya es un filtro ancho).
///
/// Cap on the values of one tag letter for resolving it by
/// branches (one per value, consultas_sqlite.dart) or probing
/// it by primary key on the auth path (conteos_sqlite.dart):
/// each branch repeats the rest of the query and its
/// parameters, so with hundreds of values the SQL and the
/// parameters grow per value and the usual `IN` path wins
/// again (rare values in bulk already entered through the
/// index there; the expensive part was materializing common
/// values, and following 128 hashtags or mentions is already
/// a wide filter).
const maxValoresTagRamas = 128;

/// Tope de kinds para resolverlos por ramas (una por kind,
/// consultas_sqlite.dart), mismo criterio que
/// [maxValoresTagRamas]: cada rama repite el resto de la
/// consulta y sus parámetros.
///
/// Cap on kinds for resolving them by branches (one per kind,
/// consultas_sqlite.dart), same criterion as
/// [maxValoresTagRamas]: each branch repeats the rest of the
/// query and its parameters.
const maxKindsRamas = 128;

/// A [Filtro] translated to SQL: the main WHERE condition plus
/// the variants the query paths need (without search, without
/// tags, without kinds), each with its own parameters.
class ConsultaSql {
  /// Creates the translation; see the fields for what each
  /// variant is for. [where] and [params] are the full filter.
  ConsultaSql(this.where, this.params,
      {this.relevancia,
      this.paramsRelevancia = const [],
      this.matchFts,
      this.terminos = const [],
      this.whereSinSearch = '1',
      this.paramsSinSearch = const [],
      this.tagLetras = const [],
      this.whereSinTags = '1',
      this.paramsSinTags = const [],
      this.kindsRamas = const [],
      this.whereSinKinds = '1',
      this.paramsSinKinds = const [],
      this.authorsExactos = false});

  /// Condición sin la palabra WHERE; `0` si nada puede coincidir.
  ///
  /// Condition without the WHERE keyword; `0` if nothing can
  /// match.
  final String where;

  /// Parameters for [where], in placeholder order.
  final List<Object?> params;

  /// NIP-50: términos de `search` ya parseados y la condición
  /// sin los LIKE de contenido, para la ventana reciente de
  /// `almacen_sqlite.dart`: traer los últimos eventos que
  /// cumplen el resto del filtro y probar los términos en Dart
  /// sobre esa ventana acotada, en vez de rankear todas las
  /// coincidencias de la base.
  ///
  /// NIP-50: the already parsed `search` terms and the
  /// condition without the content LIKEs, for the recent
  /// window in almacen_sqlite.dart: fetch the latest events
  /// matching the rest of the filter and test the terms in
  /// Dart over that bounded window, instead of ranking every
  /// match in the database.
  final List<String> terminos;

  /// Condition like [where] but without the search LIKEs.
  final String whereSinSearch;

  /// Parameters for [whereSinSearch], in placeholder order.
  final List<Object?> paramsSinSearch;

  /// NIP-50: expresión de relevancia (apariciones de los términos)
  /// para ordenar resultados de búsqueda, no por fecha. null sin
  /// `search`: un término constante en el ORDER BY (`0 * 1`)
  /// impedía usar el índice (kind, created_at) para ordenar y
  /// SQLite ordenaba TODAS las filas que matcheaban con un
  /// TEMP B-TREE antes del LIMIT — medido con
  /// banco/bench_req_count.py, 60.000 kind 1: REQ limit=1
  /// 19,83 ms de SQL contra 0,01 ms ordenando solo por fecha.
  /// Solo se usa cuando no hay [matchFts] (términos cortos): con
  /// índice FTS manda `bm25(events_fts)`, que puntúa sin armar
  /// copias del contenido por fila como el `replace` de acá —
  /// con un término común (60.000 coincidencias) la expresión
  /// costaba ~180 ms por REQ en banco/bench_busqueda.py.
  ///
  /// NIP-50: relevance expression (term occurrences) for
  /// ordering search results, not by date. Null without
  /// `search`: a constant term in the ORDER BY kept SQLite
  /// from using the (kind, created_at) index to sort, so it
  /// sorted every matching row before the LIMIT. Only used
  /// when there is no [matchFts] (short terms): with the FTS
  /// index, `bm25(events_fts)` ranks instead, scoring without
  /// building a content copy per row like the `replace` here.
  final String? relevancia;

  /// Parameters for [relevancia]: the search terms.
  final List<Object?> paramsRelevancia;

  /// NIP-50: expresión MATCH del índice FTS5 de trigramas para
  /// los términos de 3+ caracteres, o null si no hay ninguno.
  /// Va aparte del [where] porque cada consulta la usa distinto:
  /// `consultar` hace JOIN con events_fts para ordenar por
  /// bm25 y el resto (COUNT, registros, ocultos) la usa como
  /// prefiltro `rowid IN (SELECT ... MATCH ?)`. El LIKE del
  /// [where] verifica exacto sobre los candidatos, así la
  /// semántica es la de siempre (subcadena literal, acentos y
  /// puntuación incluidos; el trigram no excluye ningún match
  /// del LIKE). Un término de 1-2 caracteres no tiene
  /// trigramas: queda solo el LIKE, como antes.
  ///
  /// NIP-50: MATCH expression for the trigram FTS5 index, for
  /// terms of 3 or more characters, or null if there are
  /// none. It travels apart from [where] because each query
  /// uses it differently: `consultar` JOINs events_fts to
  /// order by bm25 and the rest (COUNT, records, hidden) use
  /// it as a `rowid IN (SELECT ... MATCH ?)` prefilter. The
  /// LIKE in [where] verifies exactly over the candidates,
  /// so the semantics stay the usual ones (literal substring,
  /// accents and punctuation included; the trigram index
  /// excludes no LIKE match). A 1-2 character term has no
  /// trigrams: only the LIKE remains, as before.
  final String? matchFts;

  /// Letras de tag del filtro (`#t: [tema, otro]`, `#p: [...]`),
  /// si trae al menos una y ninguna vacía (una vacía no
  /// matchea nada y el [where] ya lo dice con `0`), y la
  /// condición sin ninguna de ellas. La consulta ordenada por
  /// fecha (consultas_sqlite.dart) maneja desde el índice
  /// (name, value, created_at DESC, event_id) de event_tags:
  /// una letra conductora (la única, o la más rara según
  /// tag_conductor.dart), un JOIN por valor, cada rama
  /// caminando su rango ya ordenado y cortando en el LIMIT, y
  /// con varios valores las ramas se unen con UNION ALL y se
  /// deduplican por id afuera; las demás letras se prueban
  /// por PK con EXISTS. La condición `id IN (SELECT ...)` del
  /// [where] materializaba todos los ids del tag y ordenaba
  /// antes del LIMIT — un #t con 30.000 coincidencias y
  /// limit=50 tardaba 160-324 ms por WebSocket contra 0,8 ms
  /// de un tag raro (banco/bench_tag_comun.py), con dos
  /// valores comunes 735 ms, x10 valores 825 ms
  /// (banco/bench_tag_valores.py), y con dos letras
  /// (`#t + #p`) 98-333 ms aunque una fuera rara o la
  /// intersección densa (banco/bench_tag_letras.py). COUNT y
  /// registros quedan con el [where] de siempre (contar
  /// exacto sí tiene que tocar todas las coincidencias;
  /// tiene cache).
  ///
  /// Tag letters of the filter (`#t: [topic, other]`,
  /// `#p: [...]`), when it carries at least one and none is
  /// empty (an empty one matches nothing and [where] already
  /// says so with `0`), plus the condition without any of
  /// them. The date-ordered query (consultas_sqlite.dart)
  /// drives from the (name, value, created_at DESC, event_id)
  /// index of event_tags: one driving letter (the only one,
  /// or the rarest per tag_conductor.dart), one JOIN per
  /// value, each branch walking its already sorted range and
  /// stopping at the LIMIT, several values joined with UNION
  /// ALL and deduplicated by id outside; the other letters
  /// are probed by primary key with EXISTS. The
  /// `id IN (SELECT ...)` condition in [where] materialized
  /// every id of the tag and sorted before the LIMIT. COUNT
  /// and records keep the usual [where] (an exact count does
  /// have to touch every match; it has a cache).
  final List<(String, List<String>)> tagLetras;

  /// Condition like [where] but without any tag letter.
  final String whereSinTags;

  /// Parameters for [whereSinTags], in placeholder order.
  final List<Object?> paramsSinTags;

  /// Kinds del filtro si trae 2..[maxKindsRamas] (con uno solo
  /// el `kind IN (?)` ya entra por el índice y corta en el
  /// LIMIT), y la condición sin la de kinds. La consulta
  /// ordenada por fecha (consultas_sqlite.dart) hace una rama
  /// por kind caminando (kind, created_at DESC, id) y cortando
  /// en el LIMIT, unidas con UNION ALL: con el `kind IN (?, ?)`
  /// el planificador escaneaba idx_events_created probando el
  /// kind fila por fila (ese índice no lo lleva) y un
  /// `kinds [1, 7] since` reciente sobre un relay tapado de
  /// 30023 nuevos tardaba 64,9 ms por WebSocket devolviendo
  /// cero eventos, contra 0,71 ms con kinds[1] solo
  /// (banco/bench_kinds_valores.py). COUNT y registros quedan
  /// con el [where] de siempre.
  ///
  /// Kinds of the filter when it carries 2 to [maxKindsRamas]
  /// of them (with just one, `kind IN (?)` already enters
  /// through the index and stops at the LIMIT), plus the
  /// condition without the kinds one. The date-ordered query
  /// (consultas_sqlite.dart) runs one branch per kind walking
  /// (kind, created_at DESC, id) and stopping at the LIMIT,
  /// joined with UNION ALL: with `kind IN (?, ?)` the planner
  /// scanned the created_at index testing the kind row by
  /// row. COUNT and records keep the usual [where].
  final List<int> kindsRamas;

  /// Condition like [where] but without the kinds condition.
  final String whereSinKinds;

  /// Parameters for [whereSinKinds], in placeholder order.
  final List<Object?> paramsSinKinds;

  /// El filtro trae authors exactos (hex64) y no trae ids:
  /// la consulta ordenada puede forzar el índice
  /// (pubkey, created_at DESC, id) con INDEXED BY
  /// (consultas_sqlite.dart) y la pista `auth` el de kind
  /// (conteos_sqlite.dart), porque con muchos authors el
  /// planificador elige mal en ambas (ver esos archivos). Un
  /// prefijo corto interno no es igualdad por índice y con
  /// ids manda la PK, así que ahí no se fuerza nada.
  ///
  /// The filter carries exact authors (hex64) and no ids: the
  /// date-ordered query may force the (pubkey, created_at
  /// DESC, id) index with INDEXED BY (consultas_sqlite.dart)
  /// and the `auth` path the kind one (conteos_sqlite.dart),
  /// because with many authors the planner chooses badly in
  /// both (see those files). A short internal prefix is not
  /// index equality and with ids the primary key rules, so
  /// nothing is forced there.
  final bool authorsExactos;
}

/// Rango [prefijo, sucesor) equivalente a startsWith, usable por
/// índice. null si el prefijo vacío coincide con todo.
(String, String)? _rangoPrefijo(String prefijo) {
  if (prefijo.isEmpty) return null;
  final unidades = prefijo.codeUnits.toList();
  while (unidades.isNotEmpty && unidades.last == 0xFFFF) {
    unidades.removeLast();
  }
  if (unidades.isEmpty) return (prefijo, '\u{10FFFF}');
  unidades[unidades.length - 1]++;
  return (prefijo, String.fromCharCodes(unidades));
}

/// ids/authors a SQL. Un valor de 64 caracteres solo puede
/// coincidir por igualdad (la columna es hex64), así que va por
/// `IN` sobre la PK/índice; solo los prefijos cortos (< 64, uso
/// interno: el REQ exige hex64 exacto, limites.dart) van por
/// rango, y uno de más de 64 nunca coincide y se descarta.
/// Antes todo iba por rango OR: con 20.000 eventos sembrados un
/// REQ con 1.000 ids distintos tardaba 1.150 ms de mediana por
/// WebSocket (SQLite no fusiona 1.000 rangos OR con el ORDER BY
/// y escanea), contra 0,93 ms con un solo id; por `IN` el mismo
/// REQ baja a 11,98 ms, casi todo parsear/validar el mensaje
/// (banco/bench_filtro_duplicados.py).
void _prefijos(List<String> cond, List<Object?> params, String columna,
    List<String> valores) {
  if (valores.isEmpty) {
    cond.add('0');
    return;
  }
  if (valores.contains('')) return; // prefijo vacío: coincide todo
  final exactos = [
    for (final v in valores)
      if (v.length == 64) v,
  ];
  final partes = <String>[];
  if (exactos.isNotEmpty) {
    partes.add('$columna IN (${_marcas(exactos.length)})');
    params.addAll(exactos);
  }
  for (final p in valores) {
    if (p.length >= 64) continue;
    final rango = _rangoPrefijo(p)!;
    partes.add('($columna >= ? AND $columna < ?)');
    params.addAll([rango.$1, rango.$2]);
  }
  cond.add(partes.isEmpty ? '0' : '(${partes.join(' OR ')})');
}

String _marcas(int n) => List.filled(n, '?').join(', ');

/// Translates filter [f] into a [ConsultaSql]: the full WHERE
/// condition and the search/tag/kind variants described on
/// the fields. Values always travel as parameters, never
/// interpolated into the SQL text.
///
/// Every variant carries the NIP-40 expiration condition
/// (`expiration IS NULL OR expiration >= ahora`): expired
/// events are filtered in SQL instead of relying on the purge
/// having deleted them first, because the purge now runs in
/// bounded batches per query (limites.dart,
/// tandaPurgaExpirados) and an expired event may still be in
/// the table waiting for its batch. It goes first so the
/// snapshots below (without kinds, without tags, without
/// search) all inherit it with its parameter in place. The
/// composite indexes carry `expiration` as last column
/// (esquema_sqlite.dart) so id/count walks stay covering:
/// without it a kind count over 60,000 events went from
/// 4.4 ms to 34.6 ms of row lookups
/// (banco/sonda_expiracion_where.dart).
ConsultaSql filtroASql(Filtro f, {int? ahoraSegundos}) {
  final ahora = ahoraSegundos ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  // NIP-40: vencido no se sirve, purgado o no (ver arriba).
  // `events.expiration` calificado: la consulta de tags hace
  // JOIN con event_tags y el nombre pelado sería ambiguo si
  // esa tabla ganara una columna homónima.
  final cond = <String>[
    '(events.expiration IS NULL OR events.expiration >= ?)'
  ];
  final params = <Object?>[ahora];
  if (f.ids != null) _prefijos(cond, params, 'id', f.ids!);
  if (f.authors != null) _prefijos(cond, params, 'pubkey', f.authors!);
  // Foto antes de kinds: la condición sin ellos, para la
  // consulta por ramas (ver kindsRamas). Lo que sigue
  // (since/until, tags, search) se agrega a ambas.
  final condSinKinds = List<String>.of(cond);
  final paramsSinKinds = List<Object?>.of(params);
  if (f.kinds != null) {
    if (f.kinds!.isEmpty) {
      cond.add('0');
    } else {
      cond.add('kind IN (${_marcas(f.kinds!.length)})');
      params.addAll(f.kinds!);
    }
  }
  // events.created_at calificado: la consulta manejada por el
  // índice de tags hace JOIN con event_tags, que también tiene
  // created_at, y el nombre pelado sería ambiguo.
  if (f.since != null) {
    cond.add('events.created_at >= ?');
    params.add(f.since);
    condSinKinds.add('events.created_at >= ?');
    paramsSinKinds.add(f.since);
  }
  if (f.until != null) {
    cond.add('events.created_at <= ?');
    params.add(f.until);
    condSinKinds.add('events.created_at <= ?');
    paramsSinKinds.add(f.until);
  }
  // Foto antes de los tags: la condición sin ninguna letra,
  // para la consulta que maneja desde event_tags (ver
  // tagLetras). Los LIKE de search se agregan después a ambas.
  final condSinTags = List<String>.of(cond);
  final paramsSinTags = List<Object?>.of(params);
  final tagLetras =
      f.tagsFiltro.isNotEmpty && f.tagsFiltro.values.every((v) => v.isNotEmpty)
          ? [
              for (final e in f.tagsFiltro.entries) (e.key, e.value),
            ]
          : const <(String, List<String>)>[];
  for (final tag in f.tagsFiltro.entries) {
    if (tag.value.isEmpty) {
      cond.add('0');
      condSinKinds.add('0');
      continue;
    }
    // IN sobre el índice (name, value, event_id): SQLite entra por
    // los tags que coinciden, no escanea events probando EXISTS.
    final condicionTag = 'id IN (SELECT event_id FROM event_tags WHERE '
        'name = ? AND value IN (${_marcas(tag.value.length)}))';
    cond.add(condicionTag);
    params.add(tag.key);
    params.addAll(tag.value);
    condSinKinds.add(condicionTag);
    paramsSinKinds.add(tag.key);
    paramsSinKinds.addAll(tag.value);
  }
  // NIP-50: cada término debe estar en el contenido (AND).
  // Sin `lower(content)`: el LIKE de SQLite ya es insensible a
  // mayúsculas ASCII (el término viene en minúsculas de
  // terminosBusqueda) y lower() también solo baja ASCII, así
  // que el resultado es el mismo sin asignar una copia del
  // contenido por fila escaneada. `events.content` calificado:
  // con el JOIN a events_fts (que también tiene content) el
  // nombre pelado sería ambiguo.
  final terminos = terminosBusqueda(f.search);
  // Foto antes de agregar los LIKE: la ventana reciente prueba
  // los términos en Dart sobre esta condición sola.
  final whereSinSearch = cond.isEmpty ? '1' : cond.join(' AND ');
  final paramsSinSearch = List<Object?>.of(params);
  final indexables = [
    for (final t in terminos)
      if (t.runes.length >= 3) t,
  ];
  for (final t in terminos) {
    cond.add("events.content LIKE ? ESCAPE '\\'");
    params.add(patronLike(t));
    condSinTags.add("events.content LIKE ? ESCAPE '\\'");
    paramsSinTags.add(patronLike(t));
    condSinKinds.add("events.content LIKE ? ESCAPE '\\'");
    paramsSinKinds.add(patronLike(t));
  }
  final relevancia = terminos.isEmpty
      ? null
      : terminos
          .map((_) => '(length(events.content) - '
              'length(replace(lower(events.content), ?, \'\')))')
          .join(' + ');
  return ConsultaSql(cond.isEmpty ? '1' : cond.join(' AND '), params,
      relevancia: relevancia,
      paramsRelevancia: terminos,
      terminos: terminos,
      whereSinSearch: whereSinSearch,
      paramsSinSearch: paramsSinSearch,
      tagLetras: tagLetras,
      whereSinTags: condSinTags.isEmpty ? '1' : condSinTags.join(' AND '),
      paramsSinTags: paramsSinTags,
      kindsRamas: f.kinds != null &&
              f.kinds!.length >= 2 &&
              f.kinds!.length <= maxKindsRamas
          ? f.kinds!
          : const [],
      whereSinKinds: condSinKinds.isEmpty ? '1' : condSinKinds.join(' AND '),
      paramsSinKinds: paramsSinKinds,
      authorsExactos: f.ids == null &&
          f.authors != null &&
          f.authors!.isNotEmpty &&
          f.authors!.every((a) => a.length == 64),
      matchFts: indexables.isEmpty
          ? null
          : indexables
              .map((t) => '"${t.replaceAll('"', '""')}"')
              .join(' AND '));
}
