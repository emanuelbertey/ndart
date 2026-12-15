/// NIP-35 torrents, parte relay: índice kind 2003 y comentario
/// kind 2004. El relay no aloja archivos ni el .torrent: guarda
/// la metadata firmada con la que un cliente arma el magnet
/// `magnet:?xt=urn:btih:<x>` y busca por `#x`/`#t`/`#i`.
///
/// Kind 2003: `title` único no vacío y `x` único con el info
/// hash v1 (SHA-1, 40 hex minúscula, como va en el magnet) son
/// la identidad del índice; sin ellos no hay torrent que
/// anunciar. Al menos un `file` con path completo y tamaño en
/// bytes (entero decimal canónico, sin repetir path: dos
/// entradas del mismo archivo con tamaños distintos dejarían
/// al cliente adivinando). `tracker` opcional, repetible, URL
/// udp/http/https sin repetir. Categorías `t`: la spec sugiere
/// `movie`/`tv`/`HD`/`UHD`, así que acá la categoría puede ir
/// en mayúscula y perfil.dart (NIP-24, hashtag minúscula) no
/// la toca en este kind; se exige una sola palabra sin
/// espacios y sin repetir. Referencias `i` a catálogos
/// externos con los prefijos de la spec (`tcat:` camino de
/// categorías separado por comas, `newznab:` id numérico,
/// `imdb:tt…`, `tmdb:`/`ttvdb:`/`mal:`/`anilist:` id numérico
/// con segundo nivel opcional donde la base distingue tipo,
/// p. ej. `tmdb:movie:693134`); ese `i` no es el de NIP-73 y
/// contenido_externo.dart no lo toca en este kind. El
/// `content` es la descripción larga y puede ir vacío.
///
/// Kind 2004: comentario que responde a un torrent, como un
/// kind 1 con tags NIP-10: contenido no vacío y al menos un
/// `e` al evento comentado, con marcador `root` (el torrent)
/// y a lo sumo un `reply` (el comentario padre) si se usan
/// marcadores; sin marcadores vale la forma posicional vieja
/// de NIP-10. `p` de involucrados con su forma. Que el `e`
/// apunte de verdad a un 2003 guardado no se exige: el
/// torrent puede vivir en otro relay y el comentario igual
/// tiene que poder viajar.
///
/// Tags desconocidos pasan (extensiones de clientes de
/// torrents); forma inválida se rechaza y no se guarda.
///
/// NIP-35 torrents, relay side: the kind 2003 index and the
/// kind 2004 comment. The relay hosts neither files nor the
/// `.torrent`: it stores the signed metadata a client uses to
/// build the magnet link and to search by `#x`, `#t` or `#i`.
///
/// Kind 2003 needs exactly one non-empty `title` and one `x`
/// tag with the v1 info hash (SHA-1, 40 lowercase hex chars),
/// at least one `file` tag with a clean relative path and a
/// canonical byte size (no repeated paths), optional unique
/// `tracker` URLs (udp/http/https), single-word `t`
/// categories (uppercase allowed, e.g. `HD`) and `i` external
/// catalog references (`tcat:`, `newznab:`, `imdb:tt...`,
/// `tmdb:`/`ttvdb:`/`mal:`/`anilist:`). The content is the
/// long description and may be empty.
///
/// Kind 2004 is a comment on a torrent: non-empty content and
/// at least one NIP-10 `e` tag, with exactly one `root`
/// marker (the torrent) and at most one `reply` when markers
/// are used; the old positional form is also accepted. The
/// referenced torrent need not be stored on this relay.
///
/// Unknown tags pass through (torrent-client extensions); a
/// malformed shape is rejected and not stored.
library;

import 'evento.dart';

final _hex40 = RegExp(r'^[0-9a-f]{40}$');
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _categoria = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$');
final _segmentoTcat = RegExp(r'^[a-z0-9][a-z0-9-]*$');
final _enteroCanonico = RegExp(r'^(0|[1-9]\d*)$');

/// Prefijos `i` de catálogo con id numérico y segundo nivel
/// opcional (tipo de medio) según la base.
const _catalogos = {
  'tmdb': {'movie', 'tv'},
  'ttvdb': {'movie', 'series'},
  'mal': {'anime', 'manga'},
  'anilist': {'anime', 'manga'},
};

/// Hint de relay NIP-10: vacío vale (sin hint), si viene es
/// URL ws/wss con host.
bool _hintRelayValido(String valor) {
  if (valor.isEmpty) return true;
  if (valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _trackerValido(String valor) {
  if (valor.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(valor);
  return uri != null &&
      const {'udp', 'http', 'https'}.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.fragment.isEmpty &&
      !valor.contains('#');
}

bool _referenciaCatalogoValida(String valor) {
  final corte = valor.indexOf(':');
  if (corte <= 0) return false;
  final prefijo = valor.substring(0, corte);
  final resto = valor.substring(corte + 1);
  if (prefijo == 'tcat') {
    // Camino de categorías: video,movie,4k (sin vacíos).
    return resto.isNotEmpty &&
        resto.split(',').every((s) => _segmentoTcat.hasMatch(s));
  }
  if (prefijo == 'newznab') {
    return _enteroCanonico.hasMatch(resto) && resto != '0';
  }
  if (prefijo == 'imdb') {
    return RegExp(r'^tt\d{7,}$').hasMatch(resto);
  }
  final tipos = _catalogos[prefijo];
  if (tipos == null) return false;
  final partes = resto.split(':');
  if (partes.length == 1) {
    return _enteroCanonico.hasMatch(partes.single) && partes.single != '0';
  }
  return partes.length == 2 &&
      tipos.contains(partes[0]) &&
      _enteroCanonico.hasMatch(partes[1]) &&
      partes[1] != '0';
}

/// null si no es torrent/comentario o si está bien formado;
/// motivo de rechazo si no.
///
/// Returns null when [evento] is neither a torrent index
/// (kind 2003) nor a torrent comment (kind 2004), or when it
/// is well formed; otherwise returns the rejection reason,
/// an `invalid: ... (NIP-35)` message the relay can send
/// back to the publishing client.
String? motivoTorrentInvalido(Evento evento) {
  if (evento.kind == 2003) return _motivoTorrent(evento);
  if (evento.kind == 2004) return _motivoComentario(evento);
  return null;
}

String? _motivoTorrent(Evento evento) {
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-35)';

  final titulos = tags('title');
  if (titulos.length != 1 ||
      titulos.single.length != 2 ||
      titulos.single[1].trim().isEmpty) {
    return invalido('torrent exige exactamente un tag title '
        'no vacío');
  }

  final hashes = tags('x');
  if (hashes.length != 1 ||
      hashes.single.length != 2 ||
      !_hex40.hasMatch(hashes.single[1])) {
    return invalido('torrent exige exactamente un tag x con '
        'el info hash v1 (40 hex minúscula)');
  }

  final archivos = tags('file');
  if (archivos.isEmpty) {
    return invalido('torrent sin tag file: el índice lista '
        'los archivos con su tamaño');
  }
  final paths = <String>{};
  for (final archivo in archivos) {
    if (archivo.length != 3) {
      return invalido('tag file debe ser ["file", <path>, '
          '<tamaño en bytes>]');
    }
    final path = archivo[1];
    // Path completo dentro del torrent: relativo, sin salir
    // del árbol con .. ni segmentos vacíos o de relleno.
    final segmentos = path.split('/');
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.contains('\\') ||
        segmentos.any((s) => s.isEmpty || s == '.' || s == '..')) {
      return invalido('path de file "$path" no es un path '
          'relativo limpio dentro del torrent');
    }
    if (!paths.add(path)) {
      return invalido('tag file repetido para "$path"');
    }
    final tamano = archivo[2];
    // Entero decimal canónico que entra en un int de 64 bits:
    // un tamaño que no parsea deja al cliente sin poder sumar
    // el peso del torrent.
    if (!_enteroCanonico.hasMatch(tamano) || int.tryParse(tamano) == null) {
      return invalido('tamaño de file "$path" debe ser bytes '
          'en entero decimal canónico');
    }
  }

  final trackers = <String>{};
  for (final tracker in tags('tracker')) {
    if (tracker.length != 2 || !_trackerValido(tracker[1])) {
      return invalido('tag tracker debe ser URL udp/http/https '
          'con host');
    }
    if (!trackers.add(tracker[1])) {
      return invalido('tag tracker repetido: ${tracker[1]}');
    }
  }

  final categorias = <String>{};
  for (final categoria in tags('t')) {
    if (categoria.length != 2 || !_categoria.hasMatch(categoria[1])) {
      return invalido('tag t de categoría debe ser una palabra '
          '(movie, tv, HD, 4k), sin espacios');
    }
    if (!categorias.add(categoria[1])) {
      return invalido('tag t repetido: ${categoria[1]}');
    }
  }

  final referencias = <String>{};
  for (final referencia in tags('i')) {
    if (referencia.length != 2 || !_referenciaCatalogoValida(referencia[1])) {
      return invalido('tag i "${referencia.length > 1 ? referencia[1] : ''}" '
          'no es referencia de catálogo NIP-35 (tcat:/newznab:/'
          'imdb:tt…/tmdb:/ttvdb:/mal:/anilist:)');
    }
    if (!referencias.add(referencia[1])) {
      return invalido('tag i repetido: ${referencia[1]}');
    }
  }
  return null;
}

String? _motivoComentario(Evento evento) {
  String invalido(String detalle) => 'invalid: $detalle (NIP-35)';

  if (evento.content.trim().isEmpty) {
    return invalido('comentario de torrent kind 2004 sin '
        'contenido');
  }
  var roots = 0;
  var replies = 0;
  var referencias = 0;
  for (final t in evento.tags) {
    if (t.isEmpty) continue;
    if (t[0] == 'e') {
      referencias++;
      // Forma NIP-10: ["e", id, relay?, marcador?, pubkey?].
      if (t.length < 2 || t.length > 5 || !_hex64.hasMatch(t[1])) {
        return invalido('tag e de comentario debe ser '
            '["e", <id hex64>, <relay?>, <marcador?>, <pubkey?>]');
      }
      if (t.length >= 3 && !_hintRelayValido(t[2])) {
        return invalido('hint de relay del tag e debe ser '
            'URL ws/wss');
      }
      if (t.length >= 4 && t[3].isNotEmpty) {
        if (t[3] == 'root') {
          roots++;
        } else if (t[3] == 'reply') {
          replies++;
        } else if (t[3] != 'mention') {
          return invalido('marcador del tag e debe ser '
              'root/reply/mention (NIP-10)');
        }
      }
      if (t.length >= 5 && t[4].isNotEmpty && !_hex64.hasMatch(t[4])) {
        return invalido('pubkey del tag e debe ser hex64');
      }
    }
    if (t[0] == 'p') {
      if (t.length < 2 || t.length > 3 || !_hex64.hasMatch(t[1])) {
        return invalido('tag p de comentario debe ser '
            '["p", <pubkey hex64>, <relay?>]');
      }
      if (t.length == 3 && !_hintRelayValido(t[2])) {
        return invalido('hint de relay del tag p debe ser '
            'URL ws/wss');
      }
    }
  }
  if (referencias == 0) {
    return invalido('comentario kind 2004 sin tag e al torrent '
        'comentado');
  }
  // Con marcadores, el hilo tiene un solo root (el torrent) y
  // a lo sumo un reply (el padre); sin marcadores es la forma
  // posicional vieja y no se exige nada más.
  if ((roots > 0 || replies > 0) && roots != 1) {
    return invalido('comentario con marcadores NIP-10 exige '
        'exactamente un e root (el torrent)');
  }
  if (replies > 1) {
    return invalido('comentario con más de un e reply');
  }
  return null;
}
