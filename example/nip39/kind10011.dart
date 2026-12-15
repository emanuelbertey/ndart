// NIP-39, kind 10011: external identity claims.
//
// Kind 10011 is replaceable (one list per author) and its
// `content` stays empty: each claim is an `i` tag of the form
// `["i", "<platform>:<identity>", "<proof>"]`, where the proof
// points to a post/gist/message on the other platform holding
// the verification text and the author's npub. Checking the
// proof is the client's job; the relay only validates the
// shape per platform. Publishing a list with no `i` tags is
// how claims are withdrawn, and a new list replaces the old.
//
// This example builds a claims list, checks it with the same
// validation the relay runs, and shows a broken claim.
//
// Run it from the package root:
//
//   dart run example/nip39/kind10011.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/identidades_externas.dart';

void main() {
  final ana = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // Two claims: a GitHub user proved by a gist id, and a
  // Mastodon account proved by a post id.
  final claims = Evento.crear(ana,
      kind: kindIdentidadesExternas,
      content: '',
      createdAt: now,
      tags: [
        ['i', 'github:alice', '9721ce4ee4fceb91c9711ca2a6c9a5ab'],
        ['i', 'mastodon:example.org/@alice', '109775066355589974'],
      ]);
  print('claims valid: ${motivoIdentidadesExternasInvalido(claims) == null}');

  // Withdrawing every claim is just an empty list.
  final withdrawn = Evento.crear(ana,
      kind: kindIdentidadesExternas, content: '', createdAt: now + 10);
  print('withdrawn valid: '
      '${motivoIdentidadesExternasInvalido(withdrawn) == null}');

  // A Twitter proof must be the numeric tweet id, so the relay
  // rejects this list instead of storing it.
  final broken = Evento.crear(ana,
      kind: kindIdentidadesExternas,
      content: '',
      createdAt: now + 20,
      tags: [
        ['i', 'twitter:alice', 'not-a-tweet-id'],
      ]);
  print('broken proof: ${motivoIdentidadesExternasInvalido(broken)}');
}
