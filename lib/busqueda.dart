/// NIP-50: término `search` del filtro. Texto libre: todos los
/// términos deben aparecer en el contenido, sin importar
/// mayúsculas. Las extensiones `clave:valor` (p. ej.
/// `include:spam`) no se soportan y se ignoran, como manda la NIP
/// para extensiones desconocidas; el resto son términos.
library;

List<String> terminosBusqueda(String? search) {
  if (search == null) return const [];
  // Sin duplicados (orden de primera aparición): cada término se
  // traduce a un LIKE + un término FTS en consulta_sql.dart, y un
  // search de 256 caracteres puede repetir el mismo ~50 veces sin
  // cambiar qué matchea. El conjunto de resultados es el mismo;
  // solo deja de pesar doble en la relevancia de términos cortos.
  return {
    for (final t in search.toLowerCase().split(RegExp(r'\s+')))
      if (t.isNotEmpty && !t.contains(':')) t,
  }.toList();
}

bool contenidoCoincideBusqueda(String contenido, String? search) {
  final bajo = contenido.toLowerCase();
  return terminosBusqueda(search).every(bajo.contains);
}

/// Patrón LIKE con comodines escapados, para buscar el término
/// literal dentro de `content` (LIKE insensible a mayúsculas
/// ASCII; ver consulta_sql.dart).
String patronLike(String termino) =>
    '%${termino.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
