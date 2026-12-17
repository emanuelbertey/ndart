/// NIP-38 user statuses, relay side: addressable kind 30315,
/// the `d` tag is the status type (`general` and `music` are
/// defined by the spec; other types are accepted, their
/// meaning is not defined by the NIP), `content` is the
/// status text (empty = clear the status) and it may carry
/// at most one link: `r` URL, `p` profile, `e` note or `a`
/// addressable coordinate. The optional expiration is the
/// NIP-40 `expiration` tag, already validated/purged by
/// expiration.dart; custom emoji in the content are NIP-30
/// `emoji` tags and only their shape is validated here
/// (NIP-30 is not declared for this). As it is addressable,
/// the store already replaces by author+kind+`d`: a new
/// status of the same type overwrites the previous one and
/// `general`/`music` coexist.
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _shortcode = RegExp(r'^[A-Za-z0-9_-]+$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _scheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:');

bool _isValidHint(List<String> tag) {
  if (tag.length < 3 || tag[2].isEmpty) return true;
  final uri = Uri.tryParse(tag[2]);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Returns null when [event] is not a status or is well
/// formed; otherwise returns the rejection reason for the
/// relay to send back.
String? invalidStateReason(Event event) {
  if (event.kind != 30315) return null;
  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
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

  // A single r/p/e/a link, well formed for its type.
  final links = [
    for (final t in event.tags)
      if (t.isNotEmpty && const {'r', 'p', 'e', 'a'}.contains(t[0])) t
  ];
  if (links.length > 1) {
    return 'invalid: estado kind 30315 con más de un enlace '
        'r/p/e/a (NIP-38)';
  }
  if (links.isNotEmpty) {
    final tag = links.single;
    final value = tag.length >= 2 ? tag[1] : '';
    switch (tag[0]) {
      case 'r':
        // Absolute URL or URI (https://..., spotify:search:...
        // from the spec): scheme required, no spaces.
        if (!_scheme.hasMatch(value) ||
            value.length <= value.indexOf(':') + 1 ||
            value.contains(RegExp(r'\s'))) {
          return 'invalid: enlace r del estado no es URL/URI '
              'absoluta (NIP-38)';
        }
      case 'p':
        if (!_hex64.hasMatch(value)) {
          return 'invalid: enlace p del estado no es pubkey '
              'hex64 (NIP-38)';
        }
        if (!_isValidHint(tag)) {
          return 'invalid: relay hint del enlace p del estado '
              'no es ws(s) (NIP-38)';
        }
      case 'e':
        if (!_hex64.hasMatch(value)) {
          return 'invalid: enlace e del estado no es id hex64 '
              '(NIP-38)';
        }
        if (!_isValidHint(tag)) {
          return 'invalid: relay hint del enlace e del estado '
              'no es ws(s) (NIP-38)';
        }
      case 'a':
        if (!_coordinate.hasMatch(value)) {
          return 'invalid: enlace a del estado no es coordenada '
              'kind:pubkey:d (NIP-38)';
        }
        if (!_isValidHint(tag)) {
          return 'invalid: relay hint del enlace a del estado '
              'no es ws(s) (NIP-38)';
        }
    }
  }

  // Custom emoji (NIP-30) in the content: well-formed tag
  // and no repeated shortcode.
  final seen = <String>{};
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
    if (!seen.add(t[1])) {
      return 'invalid: shortcode emoji repetido en el estado '
          '(NIP-38/30)';
    }
  }
  return null;
}
