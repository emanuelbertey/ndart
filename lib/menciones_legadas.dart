/// NIP-08: menciones legadas `#[index]` en el `content` de una
/// nota kind 1 (deprecado en favor de NIP-27, pero todavía hay
/// notas viejas así y un cliente lector tiene que tratarlas).
/// Es tratamiento de cliente: al crear, el cliente agrega el
/// tag `p` (pubkey mencionada) o `e` (evento mencionado) a los
/// tags y reemplaza la referencia textual por `#[index]`, con
/// index = posición 0-based de ese tag en el array. Al leer,
/// puede reemplazar cada `#[index]` válido por la pubkey/id o
/// un enlace.
///
/// Donde el index está fuera de rango, o apunta a un tag que no
/// es `e`/`p` (ni otro que declare soportar la notación), el
/// cliente NO debe reemplazar: se muestra como texto normal.
/// Acá eso es literal: lo inválido no es mención, queda texto.
///
/// El relay no exige ni rechaza nada de esto: guarda/difunde la
/// nota y la sirve por los filtros `#p`/`#e` de los tags que
/// traiga, igual que con NIP-27.
library;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _mencion = RegExp(r'#\[([0-9]+)\]');

/// Una mención legada válida hallada en un texto. [inicio]/[fin]
/// son índices de String de Dart sobre el texto original:
/// `texto.substring(inicio, fin) == '#[$indiceTag]'`.
class MencionLegada {
  const MencionLegada(
      this.indiceTag, this.inicio, this.fin, this.tipo, this.valor);

  /// Posición 0-based del tag referido en el array de tags.
  final int indiceTag;
  final int inicio;
  final int fin;

  /// `p` (pubkey) o `e` (id de evento).
  final String tipo;

  /// Pubkey o id mencionado, hex64 en minúsculas.
  final String valor;
}

/// Extrae las menciones `#[index]` válidas de [content] contra
/// [tags], en orden de aparición. No es mención (queda texto
/// libre, sin reemplazo) si: el index tiene ceros a la izquierda
/// o es enorme, está fuera de rango, el tag referido no es
/// `e`/`p`, o su valor no es hex64 en minúsculas.
List<MencionLegada> extraerMencionesLegadas(
    String content, List<List<String>> tags) {
  final menciones = <MencionLegada>[];
  for (final m in _mencion.allMatches(content)) {
    final digitos = m.group(1)!;
    // Forma canónica: sin ceros a la izquierda (salvo el 0) y
    // sin desbordar int al parsear un index absurdo.
    if (digitos.length > 9 || (digitos.length > 1 && digitos.startsWith('0'))) {
      continue;
    }
    final indice = int.parse(digitos);
    if (indice >= tags.length) continue;
    final tag = tags[indice];
    if (tag.length < 2 || (tag[0] != 'e' && tag[0] != 'p')) continue;
    if (!_hex64.hasMatch(tag[1])) continue;
    menciones.add(MencionLegada(indice, m.start, m.end, tag[0], tag[1]));
  }
  return menciones;
}

/// Reemplaza cada mención válida por lo que devuelva [reemplazo]
/// (p. ej. `@nombre` o un enlace del cliente lector) y deja el
/// resto intacto, menciones inválidas incluidas como texto.
String reemplazarMencionesLegadas(String content, List<List<String>> tags,
    String Function(MencionLegada) reemplazo) {
  final menciones = extraerMencionesLegadas(content, tags);
  if (menciones.isEmpty) return content;
  final salida = StringBuffer();
  var desde = 0;
  for (final mencion in menciones) {
    salida.write(content.substring(desde, mencion.inicio));
    salida.write(reemplazo(mencion));
    desde = mencion.fin;
  }
  salida.write(content.substring(desde));
  return salida.toString();
}

/// Lado creador: prepara la mención de [valor] (pubkey si
/// [tipo] es `p`, id de evento si es `e`) sobre [tags]. Devuelve
/// el texto `#[index]` para poner en el content y los tags
/// resultantes: si ya había un tag igual, se reusa su index sin
/// duplicar; si no, el tag se agrega al final. [tags] no se
/// muta. Tipo o valor inválidos son error del cliente que
/// llama, no texto libre: ArgumentError.
({String texto, List<List<String>> tags}) mencionarLegado(
    List<List<String>> tags, String tipo, String valor) {
  if (tipo != 'e' && tipo != 'p') {
    throw ArgumentError('NIP-08: tipo debe ser e o p, no $tipo');
  }
  if (!_hex64.hasMatch(valor)) {
    throw ArgumentError('NIP-08: valor debe ser hex64: $valor');
  }
  for (var i = 0; i < tags.length; i++) {
    if (tags[i].length >= 2 && tags[i][0] == tipo && tags[i][1] == valor) {
      return (texto: '#[$i]', tags: tags);
    }
  }
  return (
    texto: '#[${tags.length}]',
    tags: [
      ...tags,
      [tipo, valor]
    ],
  );
}
