// NIP-25, kind 7: a reaction to a Nostr event.
//
// The content says what the reaction is: `+` (or empty)
// is a like, `-` a dislike, and anything else is taken
// as an emoji, including a custom `:shortcode:` backed by
// an `emoji` tag (NIP-30). The target rides in the tags:
// `e` with the reacted-to event id is required (the last
// `e` wins when there are several), `p` names its author,
// `a` its coordinate when it is addressable, and `k` its
// kind, so clients and relays can filter reactions by
// `#e`/`#p`/`#a`/`#k`.
//
// The relay only validates the shape: hex64 ids and
// pubkeys, a well-formed coordinate, a numeric kind, and
// the matching `emoji` tag for a shortcode. Reacting to
// external content (a web page, a podcast episode) is
// kind 17 instead, with `k`/`i` tags from NIP-73.
//
// Run it from the package root:
//
//   dart run example/nip25/kind7.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/reaccion.dart';

void main() {
  final autora = ClavesNostr.generar();
  final lector = ClavesNostr.generar();
  final nota = Evento.crear(autora, kind: 1, content: 'hola');

  // A like: `+` content, the note in `e`, its author in
  // `p`, and the note's kind in `k`.
  final like = Evento.crear(
    lector,
    kind: 7,
    content: '+',
    tags: [
      ['e', nota.id],
      ['p', nota.pubkey],
      ['k', '1'],
    ],
  );
  print('like: ${motivoReaccionInvalida(like) ?? 'ok'}');

  // A custom emoji needs its `emoji` tag: the shortcode
  // in the content and the image URL in the tag.
  final mate = Evento.crear(
    lector,
    kind: 7,
    content: ':mate:',
    tags: [
      ['e', nota.id],
      ['p', nota.pubkey],
      ['emoji', 'mate', 'https://example.com/mate.png'],
    ],
  );
  print('custom emoji: ${motivoReaccionInvalida(mate) ?? 'ok'}');

  // Broken shapes the relay rejects without storing: a
  // kind 7 with no `e` has no target, and a shortcode
  // without its `emoji` tag cannot be rendered.
  final sinObjetivo = Evento.crear(lector, kind: 7, content: '+');
  print('no target: ${motivoReaccionInvalida(sinObjetivo)}');

  final sinEmoji = Evento.crear(
    lector,
    kind: 7,
    content: ':mate:',
    tags: [
      ['e', nota.id],
    ],
  );
  print('shortcode without emoji tag: '
      '${motivoReaccionInvalida(sinEmoji)}');

  // Kind 17 reacts to external content instead: `k` is
  // the type and `i` the external identifier (NIP-73).
  final externa = Evento.crear(
    lector,
    kind: 17,
    content: '+',
    tags: [
      ['k', 'web'],
      ['i', 'https://example.com/articulo'],
    ],
  );
  print('external: ${motivoReaccionInvalida(externa) ?? 'ok'}');
}
