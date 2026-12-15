// NIP-22, kind 1111: a comment scoped to a root object.
//
// The root goes in uppercase tags (`E` event, `A`
// addressable coordinate or `I` external identifier,
// with `K` = its kind/type and `P` = its author) and
// the direct parent in lowercase (`e`/`a`/`i`, `k`,
// `p`). At the top level root and parent are the same
// object; in a reply the parent is another comment
// (`k` = 1111) and the root stays the commented
// object, so a client fetches the whole thread by
// `#A`/`#E`/`#I` and direct replies by `#e`.
// Commenting on a kind 1 note is not allowed: replies
// to notes use NIP-10 instead.
//
// This example comments on an article (kind 30023),
// replies to that comment, comments on a web page,
// and shows a kind 1 root the relay rejects, checking
// each one with the same validation the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip22/kind1111.dart

import 'package:ndart/claves.dart';
import 'package:ndart/comentario.dart';
import 'package:ndart/evento.dart';

void main() {
  final author = ClavesNostr.generar();
  final reader = ClavesNostr.generar();
  final other = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The commented object: an article, addressed by its
  // coordinate `30023:<pubkey>:mate`.
  final coordinate = '30023:${author.publica}:mate';

  // Top level: root and parent are both the article.
  final first = Evento.crear(reader,
      kind: 1111,
      content: 'Great article.',
      createdAt: now,
      tags: [
        ['A', coordinate],
        ['K', '30023'],
        ['P', author.publica],
        ['a', coordinate],
        ['k', '30023'],
        ['p', author.publica],
      ]);
  print('top level valid: ${motivoComentarioInvalido(first) == null}');

  // Reply: the root stays the article, the parent is
  // the first comment (`k` = 1111).
  final reply = Evento.crear(other,
      kind: 1111,
      content: 'Agreed.',
      createdAt: now + 1,
      tags: [
        ['A', coordinate],
        ['K', '30023'],
        ['P', author.publica],
        ['e', first.id, '', reader.publica],
        ['k', '1111'],
        ['p', reader.publica],
      ]);
  print('reply valid: ${motivoComentarioInvalido(reply) == null}');

  // External root: a web page (`I`/`K` = web), with no
  // Nostr author to point at.
  final external = Evento.crear(reader,
      kind: 1111,
      content: 'Nice page.',
      createdAt: now + 2,
      tags: [
        ['I', 'https://example.com/mate'],
        ['K', 'web'],
        ['i', 'https://example.com/mate'],
        ['k', 'web'],
      ]);
  print('external valid: ${motivoComentarioInvalido(external) == null}');

  // A kind 1 note cannot be a root: that is NIP-10.
  final note =
      Evento.crear(author, kind: 1, content: 'A note.', createdAt: now);
  final onNote = Evento.crear(reader,
      kind: 1111,
      content: 'Replying here.',
      createdAt: now + 3,
      tags: [
        ['E', note.id],
        ['K', '1'],
        ['P', author.publica],
        ['e', note.id],
        ['k', '1'],
        ['p', author.publica],
      ]);
  print('kind 1 root rejected: ${motivoComentarioInvalido(onNote)}');
}
