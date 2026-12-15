/// NIP-84 destacados (highlights), parte relay: kind 9802
/// con la porción resaltada en `content` (puede ir vacío si
/// lo resaltado es media no textual, p. ej. audio/video
/// NIP-94). La fuente se etiqueta con `a`/`e` (evento Nostr),
/// `i` (identificador externo NIP-73) o `r` (URL o texto
/// libre); la spec lo pide con SHOULD, así que un destacado
/// de texto sin fuente entra igual, pero sin contenido o con
/// `comment` (quote highlight) la fuente es lo único que
/// identifica qué se resaltó y se exige. Atribución con `p`
/// y rol final `author`/`editor` (ejemplo de la spec:
/// `["p", <pubkey>, <relay>, "author"]`), `context` opcional
/// con el texto circundante y `comment` opcional con la cita
/// del que resalta. En un quote highlight la spec exige con
/// MUST distinguir menciones de fuente/atribución: `p` de
/// mención lleva rol `mention`, `r` del comentario lleva
/// `mention` y la URL fuente lleva `source`; acá eso se
/// enforcea pidiendo rol en todo `p` y marca en todo `r`
/// cuando hay `comment`, a lo sumo un `r` `source`, y sin
/// `comment` no hay menciones que distinguir (`mention` no
/// va). El relay valida forma, guarda, difunde y filtra por
/// `#e`/`#a`/`#i`/`#r`/`#p`; cómo se renderiza la cita es
/// del cliente. Tags desconocidos pasan.
///
/// NIP-84 highlights, relay side: kind 9802 with the
/// highlighted portion in `content` (it may be empty when
/// what is highlighted is non-text media, e.g. NIP-94
/// audio/video). The source is tagged with `a`/`e` (a Nostr
/// event), `i` (a NIP-73 external identifier) or `r` (a URL
/// or free text); the spec asks for it with SHOULD, so a
/// text highlight with no source is still accepted, but
/// with no content or with `comment` (a quote highlight)
/// the source is the only thing identifying what was
/// highlighted and it is required. Attribution uses `p`
/// with a final `author`/`editor` role (spec example:
/// `["p", &lt;pubkey&gt;, &lt;relay&gt;, "author"]`), optional
/// `context` with the surrounding text and optional
/// `comment` with the highlighter's own words. In a quote
/// highlight the spec requires with MUST telling mentions
/// apart from source/attribution: a mention `p` carries
/// the `mention` role, an `r` from the comment carries
/// `mention` and the source URL carries `source`; here that
/// is enforced by requiring a role on every `p` and a mark
/// on every `r` when there is a `comment`, at most one
/// `source` `r`, and with no `comment` there are no
/// mentions to tell apart (`mention` is not allowed). The
/// relay validates the shape, stores, broadcasts and
/// filters by `#e`/`#a`/`#i`/`#r`/`#p`; how the quote is
/// rendered is up to the client. Unknown tags pass through.
library;

import 'evento.dart';

/// Kind del destacado NIP-84.
/// Kind of the NIP-84 highlight.
const kindDestacado = 9802;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
// Identificador externo NIP-73: prefijo de tipo + valor
// (isbn:..., doi:..., podcast:guid:..., geo:...), sin espacios.
// NIP-73 external identifier: type prefix + value
// (isbn:..., doi:..., podcast:guid:..., geo:...), no spaces.
final _externo = RegExp(r'^[a-z][a-z0-9-]*:\S+$');

bool _hintRelay(String valor) {
  if (valor.isEmpty) return true; // hueco para el rol/marcador
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _hintWeb(String valor) {
  if (valor.isEmpty) return true;
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// null si no es destacado o si está bien formado; motivo de
/// rechazo si no.
///
/// Null when the event is not a highlight or is well
/// formed; the rejection reason otherwise.
String? motivoDestacadoInvalido(Evento evento) {
  if (evento.kind != kindDestacado) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-84)';

  // context/comment: a lo sumo uno, con su texto.
  // context/comment: at most one each, with its text.
  String? comentario;
  for (final nombre in ['context', 'comment']) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1) {
      return invalido('tag $nombre duplicado en destacado');
    }
    if (encontrados.isNotEmpty) {
      final tag = encontrados.single;
      if (tag.length != 2 || tag[1].trim().isEmpty) {
        return invalido('tag $nombre debe ser ["$nombre", <texto>] '
            'no vacío en destacado');
      }
      if (nombre == 'comment') comentario = tag[1];
    }
  }
  final esCita = comentario != null;

  // Fuente e: id hex64, hint ws(s) y pubkey hint opcionales.
  // e source: hex64 id, optional ws(s) hint and pubkey hint.
  final es = tags('e');
  final idsE = <String>{};
  for (final tag in es) {
    if (tag.length < 2 ||
        tag.length > 4 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length >= 3 && !_hintRelay(tag[2])) ||
        (tag.length == 4 && tag[3].isNotEmpty && !_hex64.hasMatch(tag[3]))) {
      return invalido('tag e de destacado debe ser id hex64 con '
          'relay hint ws(s) y pubkey hint hex64 opcionales');
    }
    if (!idsE.add(tag[1])) {
      return invalido('tag e repetido en destacado');
    }
  }

  // Fuente a: coordenada kind:pubkey:d con hint ws(s) opcional.
  // a source: kind:pubkey:d coordinate, optional ws(s) hint.
  final as = tags('a');
  final coordsA = <String>{};
  for (final tag in as) {
    final coord = tag.length >= 2 ? _coordenada.firstMatch(tag[1]) : null;
    if (tag.length < 2 ||
        tag.length > 3 ||
        coord == null ||
        int.parse(coord.group(1)!) > 65535 ||
        (tag.length == 3 && !_hintRelay(tag[2]))) {
      return invalido('tag a de destacado debe ser coordenada '
          'kind:pubkey:d con relay hint ws(s) opcional');
    }
    if (!coordsA.add(tag[1])) {
      return invalido('tag a repetido en destacado');
    }
  }

  // Fuente i: identificador externo NIP-73 con hint web opcional.
  // i source: NIP-73 external identifier, optional web hint.
  final ies = tags('i');
  final idsI = <String>{};
  for (final tag in ies) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_externo.hasMatch(tag[1]) ||
        (tag.length == 3 && !_hintWeb(tag[2]))) {
      return invalido('tag i de destacado debe ser identificador '
          'externo NIP-73 (tipo:valor) con hint http(s) opcional');
    }
    if (!idsI.add(tag[1])) {
      return invalido('tag i repetido en destacado');
    }
  }

  // Fuente/mención r: URL o texto libre (NIP-84 lo permite;
  // por eso perfil.dart no le exige URL http(s) a este kind).
  // Marca final source/mention según haya comment o no.
  // r source/mention: URL or free text (NIP-84 allows it;
  // that is why perfil.dart does not demand an http(s) URL
  // from this kind). Final source/mention mark depending on
  // whether there is a comment or not.
  final rs = tags('r');
  final valoresR = <String>{};
  var fuentesR = 0;
  for (final tag in rs) {
    if (tag.length < 2 || tag.length > 3 || tag[1].trim().isEmpty) {
      return invalido('tag r de destacado debe ser ["r", <URL o '
          'texto>] con marca source/mention opcional');
    }
    final marca = tag.length == 3 ? tag[2] : null;
    if (marca != null && marca != 'source' && marca != 'mention') {
      return invalido('marca de tag r de destacado debe ser '
          'source o mention: $marca');
    }
    if (esCita && marca == null) {
      return invalido('destacado con comment: todo tag r lleva '
          'marca source (la fuente) o mention (del comentario)');
    }
    if (!esCita && marca == 'mention') {
      return invalido('tag r mention sin comment: la mención '
          'solo existe en el quote highlight');
    }
    if (marca == 'source') fuentesR++;
    if (!valoresR.add(tag[1])) {
      return invalido('tag r repetido en destacado');
    }
  }
  if (fuentesR > 1) {
    return invalido('destacado con más de un tag r source');
  }

  // Atribución/mención p: pubkey hex64, hint ws(s) y rol
  // final author/editor/mention (forma del ejemplo NIP-84).
  // p attribution/mention: hex64 pubkey, ws(s) hint and
  // final author/editor/mention role (the NIP-84 example
  // shape).
  final vistosP = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 2 || tag.length > 4 || !_hex64.hasMatch(tag[1])) {
      return invalido('tag p de destacado debe ser pubkey hex64 '
          'con relay hint ws(s) y rol opcionales');
    }
    if (tag.length == 3 &&
        const {'author', 'editor', 'mention'}.contains(tag[2])) {
      return invalido('el rol del tag p va como 4.º elemento, '
          'después del relay hint (puede ir vacío): '
          '["p", <pubkey>, "", "${tag[2]}"]');
    }
    if (tag.length >= 3 && !_hintRelay(tag[2])) {
      return invalido('relay hint del tag p de destacado debe '
          'ser ws(s) o vacío');
    }
    final rol = tag.length == 4 ? tag[3] : null;
    if (rol != null && rol != 'author' && rol != 'editor' && rol != 'mention') {
      return invalido('rol del tag p de destacado debe ser '
          'author, editor o mention: $rol');
    }
    if (esCita && rol == null) {
      return invalido('destacado con comment: todo tag p lleva '
          'rol author/editor (atribución) o mention (mención)');
    }
    if (!esCita && rol == 'mention') {
      return invalido('tag p mention sin comment: la mención '
          'solo existe en el quote highlight');
    }
    if (!vistosP.add('${tag[1]}|${rol ?? ''}')) {
      return invalido('tag p repetido en destacado');
    }
  }

  // Fuente presente: e/a/i, o r que no sea mención del
  // comentario. Sin contenido (media) o con comment hace
  // falta; destacado de texto pelado entra por el SHOULD.
  // Source present: e/a/i, or an r that is not a comment
  // mention. With no content (media) or with a comment it
  // is required; a bare text highlight gets in via the
  // SHOULD.
  final hayFuente = es.isNotEmpty ||
      as.isNotEmpty ||
      ies.isNotEmpty ||
      rs.any((t) => t.length < 3 || t[2] == 'source');
  if (!hayFuente && evento.content.trim().isEmpty) {
    return invalido('destacado sin contenido ni fuente: el '
        'content vacío es para media identificada por e/a/i/r');
  }
  if (!hayFuente && esCita) {
    return invalido('destacado con comment sin fuente e/a/i/r '
        'source que citar');
  }
  return null;
}
