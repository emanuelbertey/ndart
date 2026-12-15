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
///
/// NIP-08: legacy `#[index]` mentions in the `content` of a
/// kind 1 note (deprecated in favor of NIP-27, but old notes
/// still use it and a reading client has to handle them).
/// This is client-side handling: when creating, the client
/// adds the `p` tag (mentioned pubkey) or `e` tag (mentioned
/// event) to the tags and replaces the textual reference with
/// `#[index]`, where index is the 0-based position of that tag
/// in the array. When reading, it may replace each valid
/// `#[index]` with the pubkey/id or a link.
///
/// Where the index is out of range, or points at a tag that is
/// not `e`/`p` (nor another tag declaring support for this
/// notation), the client must NOT replace it: it is shown as
/// normal text. Here that is literal: an invalid reference is
/// not a mention and stays as text.
///
/// The relay neither requires nor rejects any of this: it
/// stores/forwards the note and serves it through the `#p`/
/// `#e` filters of whatever tags it carries, as with NIP-27.
library;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _mencion = RegExp(r'#\[([0-9]+)\]');

/// Una mención legada válida hallada en un texto. [inicio]/[fin]
/// son índices de String de Dart sobre el texto original:
/// `texto.substring(inicio, fin) == '#[$indiceTag]'`.
///
/// A valid legacy mention found in a text. [inicio]/[fin] are
/// Dart String indices into the original text, so
/// `texto.substring(inicio, fin)` is the `#[index]` reference.
class MencionLegada {
  const MencionLegada(
      this.indiceTag, this.inicio, this.fin, this.tipo, this.valor);

  /// Posición 0-based del tag referido en el array de tags.
  ///
  /// 0-based position of the referenced tag in the tag array.
  final int indiceTag;

  /// Start index of the reference in the original text.
  final int inicio;

  /// End index (exclusive) of the reference in the text.
  final int fin;

  /// `p` (pubkey) o `e` (id de evento).
  ///
  /// `p` (pubkey) or `e` (event id).
  final String tipo;

  /// Pubkey o id mencionado, hex64 en minúsculas.
  ///
  /// Mentioned pubkey or id, lowercase hex64.
  final String valor;
}

/// Extrae las menciones `#[index]` válidas de [content] contra
/// [tags], en orden de aparición. No es mención (queda texto
/// libre, sin reemplazo) si: el index tiene ceros a la izquierda
/// o es enorme, está fuera de rango, el tag referido no es
/// `e`/`p`, o su valor no es hex64 en minúsculas.
///
/// Extracts the valid `#[index]` mentions from [content]
/// against [tags], in order of appearance. It is not a mention
/// (it stays free text, with no replacement) if: the index has
/// leading zeros or is huge, it is out of range, the referenced
/// tag is not `e`/`p`, or its value is not lowercase hex64.
List<MencionLegada> extraerMencionesLegadas(
    String content, List<List<String>> tags) {
  final menciones = <MencionLegada>[];
  for (final m in _mencion.allMatches(content)) {
    final digitos = m.group(1)!;
    // Forma canónica: sin ceros a la izquierda (salvo el 0) y
    // sin desbordar int al parsear un index absurdo.
    // Canonical form: no leading zeros (except 0 itself) and no
    // int overflow when parsing an absurd index.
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
///
/// Replaces each valid mention with whatever [reemplazo]
/// returns (for example `@name` or a link from the reading
/// client) and leaves the rest untouched, invalid mentions
/// included as text.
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
///
/// Creator side: prepares the mention of [valor] (a pubkey if
/// [tipo] is `p`, an event id if it is `e`) over [tags].
/// Returns the `#[index]` text to put in the content and the
/// resulting tags: if an equal tag already existed, its index
/// is reused without duplicating it; otherwise the tag is
/// appended at the end. [tags] is not mutated. An invalid type
/// or value is an error by the calling client, not free text:
/// it throws ArgumentError.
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
