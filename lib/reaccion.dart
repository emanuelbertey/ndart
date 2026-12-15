/// NIP-25 Reacciones, parte relay: kind 7 reacciona a un evento
/// Nostr (tag `e` obligatorio, el último es el objetivo; `p` autor,
/// `a` coordenada si es direccionable, `k` kind reaccionado) y
/// kind 17 reacciona a contenido externo (tags `k` tipo + `i` id,
/// NIP-73). Contenido `+`/vacío = like, `-` = dislike, emoji o
/// `:shortcode:` con su tag `emoji` (NIP-30). El relay valida la
/// forma y guarda/difunde/filtra por `#e`/`#p`/`#a`/`#k`/`#i`.
///
/// NIP-25 reactions, relay side: kind 7 reacts to a Nostr
/// event (an `e` tag is required and the last one is the
/// target; `p` is the author, `a` the coordinate when the
/// target is addressable, and `k` the reacted-to kind),
/// while kind 17 reacts to external content (`k` type and
/// `i` id tags, NIP-73). The content `+` or empty means a
/// like, `-` a dislike, and an emoji or `:shortcode:` with
/// its `emoji` tag (NIP-30) a custom reaction. The relay
/// validates the shape and stores, relays, and filters by
/// `#e`/`#p`/`#a`/`#k`/`#i`.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _shortcode = RegExp(r'^:([A-Za-z0-9_-]+):$');
final _coordenada = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);

/// null si no es reacción o si está bien formada; motivo si no.
///
/// Returns `null` when [evento] is not a reaction or is
/// well formed, and the rejection reason otherwise.
///
/// Kind 7 needs at least one `e` tag holding a hex64 event
/// id (plus a hex64 pubkey hint when present); any `p` tag
/// must hold a hex64 pubkey, any `a` tag a
/// `kind:pubkey:d` coordinate, and any `k` tag a
/// non-negative numeric kind. Kind 17 instead needs
/// non-empty `k` (external type) and `i` (external id)
/// tags. On either kind, a `:shortcode:` content needs
/// exactly one matching `emoji` tag with an http(s) URL,
/// and every `emoji` tag must be well formed.
String? motivoReaccionInvalida(Evento evento) {
  if (evento.kind != 7 && evento.kind != 17) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  // Emoji custom: contenido :shortcode: exige exactamente un tag
  // emoji con ese shortcode y URL http(s); un tag emoji suelto
  // también tiene que estar bien formado.
  // Custom emoji: :shortcode: content requires exactly one
  // emoji tag with that shortcode and an http(s) URL; a
  // stray emoji tag must be well formed too.
  final emojis = tags('emoji');
  for (final t in emojis) {
    if (t.length < 3 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(t[1]) ||
        !(t[2].startsWith('https://') || t[2].startsWith('http://'))) {
      return 'invalid: tag emoji debe ser '
          '["emoji", <shortcode>, <url http(s)>] (NIP-25/30)';
    }
  }
  final corto = _shortcode.firstMatch(evento.content);
  if (corto != null &&
      (emojis.length != 1 || emojis.single[1] != corto.group(1))) {
    return 'invalid: reacción :${corto.group(1)}: sin su único '
        'tag emoji (NIP-25/30)';
  }

  if (evento.kind == 17) {
    // Contenido externo: k = tipo (web, podcast:guid, ...),
    // i = identificador externo; ambos obligatorios y no vacíos.
    // External content: k is the type (web, podcast:guid,
    // ...), i the external identifier; both are required
    // and non-empty.
    final ks = tags('k');
    final ies = tags('i');
    if (ks.isEmpty || ks.any((t) => t.length < 2 || t[1].isEmpty)) {
      return 'invalid: reacción externa sin tag k de tipo (NIP-25)';
    }
    if (ies.isEmpty || ies.any((t) => t.length < 2 || t[1].isEmpty)) {
      return 'invalid: reacción externa sin tag i (NIP-25/73)';
    }
    return null;
  }

  // Kind 7: e obligatorio (MUST de la spec), hex64; si trae
  // pubkey hint (4.º elemento) también hex64.
  // Kind 7: e is required (a MUST in the spec) and hex64;
  // a pubkey hint (fourth element), when present, is hex64
  // too.
  final es = tags('e');
  if (es.isEmpty) {
    return 'invalid: reacción kind 7 sin tag e (NIP-25)';
  }
  for (final t in es) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag e de reacción no es id hex64 (NIP-25)';
    }
    if (t.length >= 4 && t[3].isNotEmpty && !_hex64.hasMatch(t[3])) {
      return 'invalid: pubkey hint del tag e no es hex64 (NIP-25)';
    }
  }
  for (final t in tags('p')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag p de reacción no es pubkey hex64 (NIP-25)';
    }
  }
  for (final t in tags('a')) {
    if (t.length < 2 || !_coordenada.hasMatch(t[1])) {
      return 'invalid: tag a de reacción no es coordenada '
          'kind:pubkey:d (NIP-25)';
    }
  }
  for (final t in tags('k')) {
    if (t.length < 2 || int.tryParse(t[1]) == null || t[1].startsWith('-')) {
      return 'invalid: tag k de reacción no es kind numérico (NIP-25)';
    }
  }
  return null;
}
