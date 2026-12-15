/// NIP-38 Estados de usuario, parte relay: kind 30315
/// direccionable, el tag `d` es el tipo de estado (`general` y
/// `music` definidos por la spec; otros tipos se aceptan, su
/// significado no lo define la NIP), `content` es el texto del
/// estado (vacío = limpiar el estado) y puede llevar a lo sumo
/// un enlace: `r` URL, `p` perfil, `e` nota o `a` direccionable.
/// La expiración opcional es el tag `expiration` de NIP-40, que
/// ya valida/purga expiracion.dart; los emoji custom del
/// contenido son tags `emoji` de NIP-30 y acá solo se valida su
/// forma (no se declara NIP-30). Como es direccionable, el
/// almacén ya reemplaza por autor+kind+`d`: un estado nuevo del
/// mismo tipo pisa el anterior y `general`/`music` conviven.
///
/// NIP-38 user statuses, relay side: addressable kind 30315,
/// the `d` tag is the status type (`general` and `music` are
/// defined by the spec; other types are accepted, their
/// meaning is not defined by the NIP), `content` is the
/// status text (empty = clear the status) and it may carry
/// at most one link: `r` URL, `p` profile, `e` note or `a`
/// addressable coordinate. The optional expiration is the
/// NIP-40 `expiration` tag, already validated/purged by
/// expiracion.dart; custom emoji in the content are NIP-30
/// `emoji` tags and only their shape is validated here
/// (NIP-30 is not declared for this). As it is addressable,
/// the store already replaces by author+kind+`d`: a new
/// status of the same type overwrites the previous one and
/// `general`/`music` coexist.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _shortcode = RegExp(r'^[A-Za-z0-9_-]+$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _esquema = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:');

bool _hintValido(List<String> tag) {
  if (tag.length < 3 || tag[2].isEmpty) return true;
  final uri = Uri.tryParse(tag[2]);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// null si no es un estado o si está bien formado; motivo si no.
///
/// Returns null when [evento] is not a status or is well
/// formed; otherwise returns the rejection reason for the
/// relay to send back.
String? motivoEstadoInvalido(Evento evento) {
  if (evento.kind != 30315) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  final ds = tags('d');
  if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
    return 'invalid: estado kind 30315 exige exactamente un tag '
        'd de tipo (NIP-38)';
  }
  if (ds.single[1].trim() != ds.single[1] ||
      ds.single[1].contains(RegExp(r'\s'))) {
    return 'invalid: tipo de estado d con espacios (NIP-38)';
  }

  // Un solo enlace r/p/e/a, bien formado según su tipo.
  // A single r/p/e/a link, well formed for its type.
  final enlaces = [
    for (final t in evento.tags)
      if (t.isNotEmpty && const {'r', 'p', 'e', 'a'}.contains(t[0])) t
  ];
  if (enlaces.length > 1) {
    return 'invalid: estado kind 30315 con más de un enlace '
        'r/p/e/a (NIP-38)';
  }
  if (enlaces.isNotEmpty) {
    final tag = enlaces.single;
    final valor = tag.length >= 2 ? tag[1] : '';
    switch (tag[0]) {
      case 'r':
        // URL o URI absoluta (https://…, spotify:search:… de la
        // spec): esquema obligatorio, sin espacios.
        // Absolute URL or URI (https://..., spotify:search:...
        // from the spec): scheme required, no spaces.
        if (!_esquema.hasMatch(valor) ||
            valor.length <= valor.indexOf(':') + 1 ||
            valor.contains(RegExp(r'\s'))) {
          return 'invalid: enlace r del estado no es URL/URI '
              'absoluta (NIP-38)';
        }
      case 'p':
        if (!_hex64.hasMatch(valor)) {
          return 'invalid: enlace p del estado no es pubkey '
              'hex64 (NIP-38)';
        }
        if (!_hintValido(tag)) {
          return 'invalid: relay hint del enlace p del estado '
              'no es ws(s) (NIP-38)';
        }
      case 'e':
        if (!_hex64.hasMatch(valor)) {
          return 'invalid: enlace e del estado no es id hex64 '
              '(NIP-38)';
        }
        if (!_hintValido(tag)) {
          return 'invalid: relay hint del enlace e del estado '
              'no es ws(s) (NIP-38)';
        }
      case 'a':
        if (!_coordenada.hasMatch(valor)) {
          return 'invalid: enlace a del estado no es coordenada '
              'kind:pubkey:d (NIP-38)';
        }
        if (!_hintValido(tag)) {
          return 'invalid: relay hint del enlace a del estado '
              'no es ws(s) (NIP-38)';
        }
    }
  }

  // Emoji custom (NIP-30) en el contenido: tag bien formado y
  // shortcode sin repetir.
  // Custom emoji (NIP-30) in the content: well-formed tag
  // and no repeated shortcode.
  final vistos = <String>{};
  for (final t in tags('emoji')) {
    final uri = t.length >= 3 ? Uri.tryParse(t[2]) : null;
    if (t.length < 3 ||
        !_shortcode.hasMatch(t[1]) ||
        uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return 'invalid: tag emoji del estado debe ser '
          '["emoji", <shortcode>, <url http(s)>] (NIP-38/30)';
    }
    if (!vistos.add(t[1])) {
      return 'invalid: shortcode emoji repetido en el estado '
          '(NIP-38/30)';
    }
  }
  return null;
}
