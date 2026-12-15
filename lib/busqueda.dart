/// NIP-50: término `search` del filtro. Texto libre: todos los
/// términos deben aparecer en el contenido, sin importar
/// mayúsculas. Las extensiones `clave:valor` (p. ej.
/// `include:spam`) no se soportan y se ignoran, como manda la NIP
/// para extensiones desconocidas; el resto son términos.
///
/// NIP-50: the filter's `search` term. Free text: every term
/// must appear in the content, case-insensitively. The
/// `key:value` extensions (e.g. `include:spam`) are not
/// supported and are ignored, as the NIP requires for unknown
/// extensions; everything else is a search term.
library;

/// Los términos útiles de un `search` crudo: en minúsculas,
/// separados por espacios, sin duplicados (orden de primera
/// aparición) y sin extensiones `clave:valor`. `null` o un
/// `search` sin términos útiles da la lista vacía, que coincide
/// con cualquier contenido.
///
/// The useful terms of a raw `search` string: lowercased,
/// split on whitespace, deduplicated (first-appearance order)
/// and with `key:value` extensions dropped. A `null` search,
/// or one with no useful terms, yields an empty list, which
/// matches any content.
List<String> terminosBusqueda(String? search) {
  if (search == null) return const [];
  // Sin duplicados (orden de primera aparición): cada término se
  // traduce a un LIKE + un término FTS en consulta_sql.dart, y un
  // search de 256 caracteres puede repetir el mismo ~50 veces sin
  // cambiar qué matchea. El conjunto de resultados es el mismo;
  // solo deja de pesar doble en la relevancia de términos cortos.
  //
  // Deduplicated (first-appearance order): each term becomes a
  // LIKE plus an FTS term in consulta_sql.dart, and a
  // 256-character search can repeat the same one ~50 times
  // without changing what matches. The result set is the same;
  // it just stops double-counting in short-term relevance.
  return {
    for (final t in search.toLowerCase().split(RegExp(r'\s+')))
      if (t.isNotEmpty && !t.contains(':')) t,
  }.toList();
}

/// Si `contenido` cumple el `search`: todos los términos de
/// [terminosBusqueda] aparecen en el contenido, sin importar
/// mayúsculas. Sin términos útiles, siempre coincide.
///
/// Whether `contenido` satisfies `search`: every term from
/// [terminosBusqueda] appears in the content,
/// case-insensitively. With no useful terms, it always
/// matches.
bool contenidoCoincideBusqueda(String contenido, String? search) {
  final bajo = contenido.toLowerCase();
  return terminosBusqueda(search).every(bajo.contains);
}

/// Patrón LIKE con comodines escapados, para buscar el término
/// literal dentro de `content` (LIKE insensible a mayúsculas
/// ASCII; ver consulta_sql.dart).
///
/// A LIKE pattern with its wildcards escaped, to look for the
/// literal term inside `content` (LIKE is ASCII
/// case-insensitive; see consulta_sql.dart). The `%`, `_` and
/// `\` characters of the term are escaped with a backslash, so
/// they match themselves instead of acting as wildcards, and
/// the term is wrapped in `%` on both sides for a substring
/// match.
String patronLike(String termino) =>
    '%${termino.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
