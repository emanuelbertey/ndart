/// NIP-54 wiki, parte relay: artículo kind 30818
/// direccionable (varios autores pueden escribir sobre el
/// mismo tema; la identidad es el tag `d` normalizado),
/// pedido de merge kind 818 y redirect kind 30819
/// direccionable. El reemplazo por autor+kind+`d` y los
/// filtros `#d`/`#a`/`#e`/`#p` ya los resuelven
/// NIP-01/SQLite; qué artículo mostrar entre versiones
/// (reacciones, WoT, listas) lo decide el cliente. Acá solo
/// se valida la forma.
///
/// El `d` tiene que venir ya normalizado como manda la spec:
/// minúsculas, espacios como `-`, puntuación/símbolos fuera,
/// `-` repetidos colapsados y sin `-` en los bordes; letras
/// no ASCII (ñ, cirílico, japonés) y números se preservan.
/// Sin eso, "Bitcoin" y "bitcoin" serían dos temas distintos
/// y el wikilink del cliente no encontraría el artículo.
///
/// Artículo: `content` Djot no vacío (el relay no lo parsea,
/// los wikilinks son del cliente), `title`/`summary`
/// opcionales únicos, y a lo sumo una referencia `a`/`e` al
/// original del que se forkeó, con marcador `fork` o `defer`
/// en ambas si se usa marcador (la spec pide las dos juntas
/// para identificar la versión exacta). Merge 818: un `a` al
/// artículo destino 30818, un `p` a su autor (tiene que ser
/// el de la coordenada), un `e` con marcador `source` a la
/// versión a mergear y a lo sumo un `e` sin marcador a la
/// versión base. Redirect 30819: `d` normalizado y un `a` a
/// un 30818 de otro tema (redirigir a sí mismo es un loop).
/// Tags desconocidos pasan: los clientes agregan los suyos
/// (p. ej. `category`, `published_at`) sin que el relay los
/// entienda.
///
/// NIP-54 wiki, relay side: the addressable article kind
/// 30818 (several authors can write about the same topic;
/// the identity is the normalized `d` tag), the merge
/// request kind 818 and the addressable redirect kind
/// 30819. Replacement by author+kind+`d` and the `#d`/`#a`/
/// `#e`/`#p` filters are already handled by NIP-01/SQLite;
/// which article to show among versions (reactions, WoT,
/// lists) is the client's call. Here only the shape is
/// validated.
///
/// The `d` must arrive already normalized as the spec
/// requires: lowercase, spaces as `-`, punctuation/symbols
/// dropped, repeated `-` collapsed and no `-` at the edges;
/// non-ASCII letters (ñ, Cyrillic, Japanese) and digits are
/// preserved. Without that, "Bitcoin" and "bitcoin" would
/// be two different topics and the client's wikilink would
/// not find the article.
///
/// Article: non-empty Djot `content` (the relay does not
/// parse it, wikilinks belong to the client), optional
/// unique `title`/`summary`, and at most one `a`/`e`
/// reference to the original it was forked from, with a
/// `fork` or `defer` marker on both if a marker is used
/// (the spec asks for the two together to identify the
/// exact version). Merge 818: one `a` to the target 30818
/// article, one `p` to its author (it must match the
/// coordinate's), one `e` with a `source` marker to the
/// version to merge and at most one unmarked `e` to the
/// base version. Redirect 30819: normalized `d` and one
/// `a` to a 30818 of another topic (redirecting to itself
/// is a loop). Unknown tags pass through: clients add their
/// own (e.g. `category`, `published_at`) without the relay
/// understanding them.
library;

import 'evento.dart';

/// Kind of the addressable NIP-54 wiki article.
const kindArticuloWiki = 30818;

/// Kind of the NIP-54 wiki merge request.
const kindMergeWiki = 818;

/// Kind of the addressable NIP-54 wiki redirect.
const kindRedirectWiki = 30819;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _letraNumero = RegExp(r'^[\p{L}\p{M}\p{N}]$', unicode: true);
final _espacio = RegExp(r'^\s$');

/// Normalización del `d` de NIP-54: minúsculas, espacios a
/// `-`, puntuación/símbolos fuera, `-` colapsados y sin
/// bordes. "What's Up?" -> "whats-up", "Ñoño" -> "ñoño".
///
/// Normalization of the NIP-54 `d` tag: lowercase, spaces
/// to `-`, punctuation/symbols dropped, `-` collapsed and
/// trimmed from the edges. "What's Up?" becomes "whats-up",
/// "Ñoño" becomes "ñoño".
String normalizarDTagWiki(String valor) {
  final salida = StringBuffer();
  var ultimoFueGuion = true; // también recorta el borde inicial
  for (final runa in valor.toLowerCase().runes) {
    final letra = String.fromCharCode(runa);
    if (_letraNumero.hasMatch(letra)) {
      salida.write(letra);
      ultimoFueGuion = false;
    } else if (letra == '-' || _espacio.hasMatch(letra)) {
      if (!ultimoFueGuion) {
        salida.write('-');
        ultimoFueGuion = true;
      }
    }
    // Puntuación y símbolos se descartan sin dejar guion.
  }
  var resultado = salida.toString();
  if (resultado.endsWith('-')) {
    resultado = resultado.substring(0, resultado.length - 1);
  }
  return resultado;
}

bool _hintValido(String valor) {
  if (valor.isEmpty) return true; // hueco para el marcador
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Coordenada wiki `30818:<pubkey>:<d normalizado>`; devuelve
/// (pubkey, d) o null si no tiene esa forma.
(String, String)? _coordenadaWiki(String valor) {
  final partes = valor.split(':');
  if (partes.length < 3 || partes[0] != '$kindArticuloWiki') return null;
  final pubkey = partes[1];
  final d = partes.sublist(2).join(':');
  if (!_hex64.hasMatch(pubkey) || d.isEmpty || d != normalizarDTagWiki(d)) {
    return null;
  }
  return (pubkey, d);
}

/// null si no es wiki o si está bien formado; motivo de
/// rechazo si no.
///
/// Null when [evento] is not a wiki event or is well
/// formed; the rejection reason otherwise.
String? motivoWikiInvalido(Evento evento) {
  if (evento.kind != kindArticuloWiki &&
      evento.kind != kindMergeWiki &&
      evento.kind != kindRedirectWiki) {
    return null;
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-54)';

  // `d` único y normalizado en artículo y redirect; el merge
  // 818 es regular y no lleva identidad propia.
  String? dPropio;
  if (evento.kind != kindMergeWiki) {
    final ds = tags('d');
    if (ds.length != 1 || ds.single.length != 2) {
      return invalido('wiki exige exactamente un tag d');
    }
    dPropio = ds.single[1];
    if (dPropio.isEmpty || dPropio != normalizarDTagWiki(dPropio)) {
      return invalido('tag d de wiki no está normalizado: '
          '"$dPropio" debería ser "${normalizarDTagWiki(dPropio)}"');
    }
  }

  if (evento.kind == kindArticuloWiki) {
    if (evento.content.trim().isEmpty) {
      return invalido('artículo wiki sin contenido');
    }
    for (final nombre in ['title', 'summary']) {
      final encontrados = tags(nombre);
      if (encontrados.length > 1) {
        return invalido('tag $nombre duplicado en artículo wiki');
      }
      if (encontrados.isNotEmpty &&
          (encontrados.single.length != 2 ||
              encontrados.single[1].trim().isEmpty)) {
        return invalido('tag $nombre vacío o con elementos de más '
            'en artículo wiki');
      }
    }
    // Referencia al original: a lo sumo un `a` y un `e`, con
    // el mismo marcador (fork/defer) en los dos o en ninguno.
    final as = tags('a');
    final es = tags('e');
    if (as.length > 1 || es.length > 1) {
      return invalido('artículo wiki con más de una referencia '
          'a/e al original');
    }
    String? marcadorA;
    if (as.isNotEmpty) {
      final tag = as.single;
      final coordenada = tag.length >= 2 ? _coordenadaWiki(tag[1]) : null;
      if (tag.length < 2 ||
          tag.length > 4 ||
          coordenada == null ||
          (tag.length >= 3 && !_hintValido(tag[2]))) {
        return invalido('referencia a de wiki debe ser coordenada '
            '30818:<pubkey>:<d> con relay hint ws(s) opcional');
      }
      if (coordenada.$1 == evento.pubkey && coordenada.$2 == dPropio) {
        return invalido('artículo wiki que se referencia a sí mismo');
      }
      marcadorA = tag.length == 4 ? tag[3] : null;
    }
    String? marcadorE;
    if (es.isNotEmpty) {
      final tag = es.single;
      if (tag.length < 2 ||
          tag.length > 4 ||
          !_hex64.hasMatch(tag[1]) ||
          (tag.length >= 3 && !_hintValido(tag[2]))) {
        return invalido('referencia e de wiki debe ser id hex64 '
            'con relay hint ws(s) opcional');
      }
      marcadorE = tag.length == 4 ? tag[3] : null;
    }
    for (final marcador in [marcadorA, marcadorE]) {
      if (marcador != null && marcador != 'fork' && marcador != 'defer') {
        return invalido('marcador de wiki debe ser fork o defer: '
            '$marcador');
      }
    }
    if (marcadorA != marcadorE) {
      return invalido('fork/defer de wiki va en el tag a y en el '
          'tag e a la vez, con el mismo marcador');
    }
    return null;
  }

  if (evento.kind == kindRedirectWiki) {
    final as = tags('a');
    if (as.length != 1) {
      return invalido('redirect wiki exige exactamente un tag a '
          'al artículo destino');
    }
    final tag = as.single;
    final coordenada = tag.length >= 2 ? _coordenadaWiki(tag[1]) : null;
    if (tag.length < 2 ||
        tag.length > 3 ||
        coordenada == null ||
        (tag.length == 3 && !_hintValido(tag[2]))) {
      return invalido('redirect wiki debe apuntar a coordenada '
          '30818:<pubkey>:<d> con relay hint ws(s) opcional');
    }
    if (coordenada.$2 == dPropio) {
      return invalido('redirect wiki a su propio tema ($dPropio) '
          'es un loop');
    }
    return null;
  }

  // Merge 818: destino (a + p coherentes), source obligatorio
  // y base opcional.
  final as = tags('a');
  if (as.length != 1) {
    return invalido('merge wiki exige exactamente un tag a al '
        'artículo que se quiere modificar');
  }
  final tagA = as.single;
  final coordenada = tagA.length >= 2 ? _coordenadaWiki(tagA[1]) : null;
  if (tagA.length < 2 ||
      tagA.length > 3 ||
      coordenada == null ||
      (tagA.length == 3 && !_hintValido(tagA[2]))) {
    return invalido('tag a de merge wiki debe ser coordenada '
        '30818:<pubkey>:<d> con relay hint ws(s) opcional');
  }
  final ps = tags('p');
  if (ps.length != 1 ||
      ps.single.length < 2 ||
      ps.single.length > 3 ||
      !_hex64.hasMatch(ps.single[1]) ||
      (ps.single.length == 3 && !_hintValido(ps.single[2]))) {
    return invalido('merge wiki exige exactamente un tag p al '
        'autor destino, con relay hint ws(s) opcional');
  }
  if (ps.single[1] != coordenada.$1) {
    return invalido('tag p de merge wiki no es el autor de la '
        'coordenada destino');
  }
  String? source;
  String? base;
  for (final tag in tags('e')) {
    if (tag.length < 2 ||
        tag.length > 4 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length >= 3 && !_hintValido(tag[2]))) {
      return invalido('tag e de merge wiki debe ser id hex64 con '
          'relay hint ws(s) opcional');
    }
    final marcador = tag.length == 4 ? tag[3] : null;
    if (marcador == 'source') {
      if (source != null) {
        return invalido('merge wiki con más de un e source');
      }
      source = tag[1];
    } else if (marcador == null) {
      if (base != null) {
        return invalido('merge wiki con más de un e base');
      }
      base = tag[1];
    } else {
      return invalido('marcador e de merge wiki debe ser source: '
          '$marcador');
    }
  }
  if (source == null) {
    return invalido('merge wiki sin tag e con marcador source '
        '(la versión a mergear)');
  }
  if (source == base) {
    return invalido('merge wiki con source igual a la versión base');
  }
  return null;
}
