// NIP-30, kind 1: a note with custom emoji.
//
// A custom emoji is written in the content as
// `:shortcode:` and defined by an `emoji` tag:
// `["emoji", <shortcode>, <image-url>, <set-address>?]`.
// The shortcode uses only alphanumerics, `-` and `_`; the
// optional fourth element points at the kind 30030 emoji
// set (NIP-51) the emoji came from, as
// `30030:<pubkey hex64>:<d>`. Clients emojify only when
// the tag is present: a bare `:shortcode:` with no tag is
// plain text. The same tag is the item of the 10030/30030
// lists and also appears in kinds 0, 7, 1111 and 30315.
//
// This example builds a note using two custom emoji, one
// of them credited to its set, and checks it with the
// same validation the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip30/kind1.dart

import 'package:ndart/claves.dart';
import 'package:ndart/emoji.dart';
import 'package:ndart/evento.dart';

void main() {
  final author = ClavesNostr.generar();
  final setOwner = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The note: each `:shortcode:` in the content has its
  // `emoji` tag with the image URL, and `:mate:` also
  // names the 30030 set it came from.
  final note = Evento.crear(author,
      kind: 1,
      content: 'Morning :mate: time to water the :termo-2:',
      createdAt: now,
      tags: [
        [
          'emoji',
          'mate',
          'https://example.com/mate.png',
          '30030:${setOwner.publica}:bebidas',
        ],
        ['emoji', 'termo-2', 'https://example.com/termo.png'],
      ]);
  print('note valid: ${motivoEmojiInvalido(note) == null}');

  // A `:shortcode:` with no tag is not an error: it stays
  // plain text, so this note passes too.
  final plain = Evento.crear(author,
      kind: 1, content: 'just text :mate:', createdAt: now + 10);
  print('untagged shortcode valid: '
      '${motivoEmojiInvalido(plain) == null}');

  // Two images for the same shortcode would be ambiguous
  // for the client, so a repeated shortcode is rejected.
  final repeated = Evento.crear(author,
      kind: 1,
      content: ':mate:',
      createdAt: now + 20,
      tags: [
        ['emoji', 'mate', 'https://example.com/a.png'],
        ['emoji', 'mate', 'https://example.com/b.png'],
      ]);
  print('repeated shortcode: ${motivoEmojiInvalido(repeated)}');
}
