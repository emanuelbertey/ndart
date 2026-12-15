// NIP-51, kind 10000: the mute list.
//
// Kind 10000 is a standard replaceable list: only the
// latest one per author is kept. Public mute items are
// tags: `p` for a muted pubkey, `t` for a hashtag,
// `word` for a muted word (lowercase, per the spec) and
// `e` for a muted thread. Private items belong in
// `content`, NIP-44 encrypted to oneself; a plain-text
// JSON list there is rejected, because the relay must
// never store the private items readable.
//
// This example builds a valid mute list and two rejected
// ones, checking each with the same validation the
// relay runs.
//
// Run it from the package root:
//
//   dart run example/nip51/kind10000.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/listas.dart';

void main() {
  final me = ClavesNostr.generar();
  final other = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A muted pubkey, hashtag and word, all public.
  final list =
      Evento.crear(me, kind: 10000, content: '', createdAt: now, tags: [
    ['p', other.publica],
    ['t', 'spam'],
    ['word', 'spoiler'],
  ]);
  print('mute list valid: ${motivoListaInvalida(list) == null}');

  // Muted words must be lowercase.
  final upper =
      Evento.crear(me, kind: 10000, content: '', createdAt: now + 1, tags: [
    ['word', 'Spoiler'],
  ]);
  print('uppercase word rejected: ${motivoListaInvalida(upper)}');

  // Private items in plain text are never stored; they
  // must be encrypted in `content`.
  final plain = Evento.crear(me,
      kind: 10000, content: '[["p","${other.publica}"]]', createdAt: now + 2);
  print('plain private items rejected: ${motivoListaInvalida(plain)}');
}
