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

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/reaction.dart';

void main() {
  final autora = NostrKeys.generate();
  final lector = NostrKeys.generate();
  final nota = Event.create(autora, kind: 1, content: 'hola');

  // A like: `+` content, the note in `e`, its author in
  // `p`, and the note's kind in `k`.
  final like = Event.create(
    lector,
    kind: 7,
    content: '+',
    tags: [
      ['e', nota.id],
      ['p', nota.pubkey],
      ['k', '1'],
    ],
  );
  print('like: ${invalidReactionReason(like) ?? 'ok'}');

  // A custom emoji needs its `emoji` tag: the shortcode
  // in the content and the image URL in the tag.
  final mate = Event.create(
    lector,
    kind: 7,
    content: ':mate:',
    tags: [
      ['e', nota.id],
      ['p', nota.pubkey],
      ['emoji', 'mate', 'https://example.com/mate.png'],
    ],
  );
  print('custom emoji: ${invalidReactionReason(mate) ?? 'ok'}');

  // Broken shapes the relay rejects without storing: a
  // kind 7 with no `e` has no target, and a shortcode
  // without its `emoji` tag cannot be rendered.
  final sinObjetivo = Event.create(lector, kind: 7, content: '+');
  print('no target: ${invalidReactionReason(sinObjetivo)}');

  final sinEmoji = Event.create(
    lector,
    kind: 7,
    content: ':mate:',
    tags: [
      ['e', nota.id],
    ],
  );
  print(
    'shortcode without emoji tag: '
    '${invalidReactionReason(sinEmoji)}',
  );

  // Kind 17 reacts to external content instead: `k` is
  // the type and `i` the external identifier (NIP-73).
  final externa = Event.create(
    lector,
    kind: 17,
    content: '+',
    tags: [
      ['k', 'web'],
      ['i', 'https://example.com/articulo'],
    ],
  );
  print('external: ${invalidReactionReason(externa) ?? 'ok'}');
}
