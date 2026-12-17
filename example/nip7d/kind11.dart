// NIP-7D, kind 11: a forum thread.
//
// The thread text goes in `content` and a `title` tag names
// the thread for the thread list. Replies are not kind 11:
// they are NIP-22 comments (kind 1111) pointing at this
// event as their root. This example builds a thread and
// checks its shape with the same validation the relay runs
// on the way in.
//
// Run it from the package root:
//
//   dart run example/nip7d/kind11.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/forum.dart';

void main() {
  final autor = ClavesNostr.generar();

  final hilo = Evento.crear(
    autor,
    kind: 11,
    content: 'Tell us how the forum worked for you.',
    tags: [
      ['title', 'Forum experiences'],
      ['t', 'forum'],
    ],
  );

  print('kind: ${hilo.kind}');
  print('title: ${hilo.tags.first[1]}');
  // Null means well formed: text plus one single-line title.
  print('rejection reason: ${invalidForumReason(hilo)}');

  // Without a title it still gets in (SHOULD, not MUST), but
  // an empty thread or two titles are rejected.
  final sinTexto = Evento.crear(autor, kind: 11, content: '  ');
  print('empty thread: ${invalidForumReason(sinTexto)}');
}
