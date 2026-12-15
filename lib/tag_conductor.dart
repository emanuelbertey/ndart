/// Elección de la letra de tag que maneja una consulta con
/// varias letras (`#t` + `#p`): se camina el índice
/// (name, value, created_at DESC, event_id) de la letra más
/// rara y las demás se prueban por PK, en vez de
/// materializar los ids de cada letra con `IN (SELECT ...)`
/// y ordenar antes del LIMIT — con 60.000 eventos sembrados,
/// `#t [tema] + #p [autor]` (30.000 contra 30 menciones)
/// tardaba ~98-101 ms por WebSocket y `#t + #s` denso
/// 333 ms, contra 3,5 ms de `#t` solo
/// (banco/bench_tag_letras.py). Manejar desde la letra común
/// probando la rara sería peor que materializar si la
/// intersección es rala (caminar 30.000 filas probando PK),
/// así que la rareza se mide, no se adivina por la letra:
/// conteo por el índice acotado a [topeConteoTag] filas
/// (~0,6 ms una letra común; una rara cuenta exacto en
/// menos, y el tope distingue una letra de 3.000
/// coincidencias —`#p` x100 autores— de una de 30.000). Con
/// todas comunes el conteo empata en el tope y maneja la
/// primera: si la intersección es densa el LIMIT corta
/// enseguida y si es disjunta se camina una letra entera
/// probando la otra por PK.
///
/// Choosing which tag letter drives a query with several
/// letters (`#t` plus `#p`): walk the (name, value,
/// created_at DESC, event_id) index of the rarest letter
/// and probe the others by primary key, instead of
/// materializing each letter's ids and sorting before the
/// LIMIT. Rarity is measured, not guessed from the letter:
/// a count over the index bounded by [topeConteoTag] rows.
/// If every letter is common the counts tie at the cap and
/// the first one drives: a dense intersection is cut short
/// by the LIMIT, a disjoint one walks a whole letter while
/// probing the other by primary key.
library;

import 'consulta_sql.dart';
import 'filtro.dart';
import 'sqlite_preparadas.dart';

/// Tope del conteo de rareza por letra: alcanza para
/// distinguir una letra rara de una común sin caminarla
/// entera; el conteo de la siguiente letra se acota además
/// a lo que ya se sabe de la mejor (si la mejor tiene 30,
/// contar la otra hasta 31 basta para descartarla).
///
/// Cap for the per-letter rarity count: enough to tell a
/// rare letter from a common one without walking it whole;
/// each next letter is also bounded by what is already
/// known of the best one.

const topeConteoTag = 8193;

/// La letra conductora entre [letras] (todas con valores):
/// la de menor conteo acotado, entre las que pueden manejar
/// por ramas ([maxValoresTagRamas] valores como mucho; una
/// letra con cientos de valores queda como EXISTS probada
/// por PK). null si ninguna puede manejar y toca el `where`
/// de siempre. Con una sola letra no se cuenta nada: es la
/// conductora, como antes de existir este archivo.
///
/// The driving letter among [letras] (all with values): the
/// one with the lowest bounded count, among those able to
/// drive by branches ([maxValoresTagRamas] values at most;
/// a letter with hundreds of values stays an EXISTS probed
/// by primary key). Null when none can drive and the usual
/// `where` applies. With a single letter nothing is
/// counted: it is the driver, as before this file existed.

(String, List<String>)? letraConductora(
    SentenciasPreparadas preparadas, List<(String, List<String>)> letras) {
  final candidatas = [
    for (final letra in letras)
      if (letra.$2.length <= maxValoresTagRamas) letra,
  ];
  if (candidatas.isEmpty) return null;
  if (letras.length == 1) return candidatas.single;
  (String, List<String>)? mejor;
  var mejorConteo = topeConteoTag;
  for (final letra in candidatas) {
    // Contar hasta mejorConteo: si llega al tope no es más
    // rara que la mejor conocida y no hace falta el total.
    // Count only up to mejorConteo: reaching the cap means
    // it is no rarer than the best known, total unneeded.
    final conteo = preparadas.selectPreparada(
        'SELECT count(*) AS c FROM (SELECT 1 FROM event_tags '
        'WHERE name = ? AND value IN '
        '(${List.filled(letra.$2.length, '?').join(', ')}) '
        'LIMIT $mejorConteo)',
        [letra.$1, ...letra.$2]).first['c'] as int;
    if (mejor == null || conteo < mejorConteo) {
      mejor = letra;
      mejorConteo = conteo;
      if (conteo == 0) break; // nada puede ser más raro
      // Nothing can be rarer than zero.
    }
  }
  return mejor;
}

/// Cómo se prueban las letras que no manejan, sin
/// materializar sus ids: una de un solo valor va como JOIN
/// contra la PK (event_id, name, value) de event_tags —a lo
/// sumo una fila por evento, no duplica— y una de varios
/// valores como EXISTS por la misma PK (un JOIN
/// multiplicaría el evento si trae dos valores aceptados y
/// se comería el LIMIT). Devuelve los JOIN para el FROM
/// (con sus parámetros, que en el SQL van antes que los del
/// WHERE) y la condición EXISTS para el WHERE (con los
/// suyos). El EXISTS referencia `event_tags.event_id` y no
/// `events.id`: así el planificador prueba la otra letra
/// antes de buscar el evento y solo lo busca si cumple —
/// en el peor caso (dos letras comunes disjuntas) caminar
/// la conductora probando la otra bajó de ~459 a ~392 ms de
/// SQL con 120.000 eventos, y el JOIN de un valor con el
/// orden fijado por CROSS JOIN en consultas_sqlite.dart a
/// ~238 ms, contra ~392 materializando ambas letras.
///
/// How the non-driving letters are probed without
/// materializing their ids: a single-value letter becomes
/// a JOIN against the event_tags primary key (event_id,
/// name, value) — at most one row per event, so no
/// duplicates — and a multi-value letter becomes an EXISTS
/// over the same key (a JOIN would multiply an event
/// carrying two accepted values and eat the LIMIT).
/// Returns the JOINs for the FROM clause (with their
/// parameters, which come before the WHERE ones in the
/// SQL) and the EXISTS condition for the WHERE clause
/// (with its own). The EXISTS references
/// `event_tags.event_id`, not `events.id`, so the planner
/// probes the other letter before fetching the event and
/// only fetches it when it matches.

({
  String joins,
  List<Object?> paramsJoins,
  String donde,
  List<Object?> paramsDonde
}) pruebanOtrasLetras(
    List<(String, List<String>)> letras, (String, List<String>) conductora) {
  final joins = StringBuffer();
  final paramsJoins = <Object?>[];
  final cond = <String>[];
  final paramsDonde = <Object?>[];
  var n = 0;
  for (final letra in letras) {
    if (identical(letra, conductora)) continue;
    if (letra.$2.length == 1) {
      joins.write(' CROSS JOIN event_tags otra$n '
          'ON otra$n.event_id = event_tags.event_id '
          'AND otra$n.name = ? AND otra$n.value = ?');
      paramsJoins.addAll([letra.$1, letra.$2.single]);
      n++;
    } else {
      cond.add('EXISTS (SELECT 1 FROM event_tags otra '
          'WHERE otra.event_id = event_tags.event_id '
          'AND otra.name = ? AND otra.value IN '
          '(${List.filled(letra.$2.length, '?').join(', ')}))');
      paramsDonde.add(letra.$1);
      paramsDonde.addAll(letra.$2);
    }
  }
  return (
    joins: joins.toString(),
    paramsJoins: paramsJoins,
    donde: cond.isEmpty ? '1' : cond.join(' AND '),
    paramsDonde: paramsDonde,
  );
}

/// Tope del conteo de rareza del resto del filtro (ver
/// [restoMasRaroQueTag]): si una dimensión del resto matchea
/// más que esto, manejar desde events juntaría y ordenaría
/// demasiadas filas y conviene caminar el tag cortando en el
/// LIMIT. Contar hasta el tope cuesta ~0,07 ms por kinds y
/// ~0,5 ms por authors (el portón prueba el kind sobre la fila)
/// en el caso denso, contra los ~3 ms del REQ denso entero.
///
/// Cap for the rarity count of the rest of the filter (see
/// [restoMasRaroQueTag]): if a dimension of the rest
/// matches more than this, driving from events would join
/// and sort too many rows and walking the tag, cut by the
/// LIMIT, is better.

const topeConteoResto = 1024;

/// ¿Conviene manejar la consulta desde `events` en vez de
/// desde la letra conductora? Caminar el tag prueba el resto
/// del filtro sobre cada evento del tag: con un #t de 30.000
/// coincidencias y un resto vacío o raro (kinds[7] sin ese
/// tag, un autor con 30 eventos ninguno con el tag) eran
/// 39,5-77,7 ms por WebSocket devolviendo cero o 30 eventos,
/// contra 2,9 ms del caso denso kinds[1] + #t
/// (banco/bench_tag_resto.py). Desde events, por el índice de
/// kind/pubkey/PK, el tag se prueba por PK sobre los pocos
/// candidatos y se ordenan solo esos.
///
/// La rareza del resto se estima por dimensión, no por la
/// intersección: conteo acotado de kinds y de authors exactos
/// por su índice (ids ya se sabe cuántos son), y manda la
/// dimensión más rara. Contar la intersección misma podría
/// escanear una dimensión entera probando la otra cuando cada
/// una es densa pero juntas son vacías; con la estimación por
/// dimensión ese caso queda caminando el tag, como antes, y
/// el conteo nunca pasa del tope. since/until no cuentan: el
/// rango ya acota la caminata del tag por su índice. El
/// portón de privados entra en el conteo (kinds[1059] anónimo
/// matchea cero servibles aunque haya 30.000 wraps) y el de
/// grupos no: es solo una estimación y probarlo por fila
/// saldría más caro que lo que ahorra. Si el resto estimado
/// no supera el tope y la letra conductora tiene más
/// coincidencias que él (conteo acotado a estimado + 1),
/// maneja events; si el tag es lo raro, sigue manejando él.
///
/// Whether the query should drive from `events` instead of
/// from the driving tag letter. Walking the tag probes the
/// rest of the filter on every tagged event, which is slow
/// when the tag is common but the rest is empty or rare;
/// from events, through the kind/pubkey/primary-key index,
/// the tag is probed by primary key on the few candidates
/// and only those are sorted.
///
/// The rest's rarity is estimated per dimension, not by
/// intersection: bounded counts of kinds and of exact
/// authors over their indexes (the ids count is already
/// known), and the rarest dimension wins. Counting the
/// intersection itself could scan a whole dimension probing
/// the other when each is dense but together empty; with
/// the per-dimension estimate that case keeps walking the
/// tag and the count never exceeds the cap. since/until do
/// not count: the range already bounds the tag walk through
/// its index. The private-events gate enters the count and
/// the group gate does not: it is only an estimate and
/// probing it per row would cost more than it saves. If
/// the estimate does not exceed the cap and the driving
/// letter has more matches than it (count bounded to
/// estimate + 1), events drives; if the tag is the rare
/// side, it keeps driving.

bool restoMasRaroQueTag(
    SentenciasPreparadas preparadas,
    Filtro filtro,
    (String, List<String>) conductora,
    String porton,
    List<Object?> paramsPorton) {
  int? estimado;
  void considerar(int conteo) {
    if (estimado == null || conteo < estimado!) estimado = conteo;
  }

  int conteoAcotado(String condicion, List<Object?> params) =>
      preparadas.selectPreparada(
          'SELECT count(*) AS c FROM (SELECT 1 FROM events '
          'WHERE $condicion AND $porton LIMIT ${topeConteoResto + 1})',
          [...params, ...paramsPorton]).first['c'] as int;
  if (filtro.ids != null) considerar(filtro.ids!.length);
  if (filtro.kinds != null && filtro.kinds!.isNotEmpty) {
    considerar(conteoAcotado(
        'kind IN (${List.filled(filtro.kinds!.length, '?').join(', ')})',
        filtro.kinds!));
  }
  final authors = filtro.authors;
  if (authors != null &&
      authors.isNotEmpty &&
      authors.every((a) => a.length == 64)) {
    considerar(conteoAcotado(
        'pubkey IN (${List.filled(authors.length, '?').join(', ')})', authors));
  }
  if (estimado == null || estimado! > topeConteoResto) return false;
  final delTag = preparadas.selectPreparada(
      'SELECT count(*) AS c FROM (SELECT 1 FROM event_tags '
      'WHERE name = ? AND value IN '
      '(${List.filled(conductora.$2.length, '?').join(', ')}) '
      'LIMIT ${estimado! + 1})',
      [conductora.$1, ...conductora.$2]).first['c'] as int;
  return delTag > estimado!;
}
