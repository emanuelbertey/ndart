// NIP-70, kind 1: a protected text note.
//
// Adding the `["-"]` tag marks an event as protected: a relay
// must only accept it from its author, authenticated on the
// connection through NIP-42 with the same pubkey. Anyone else
// republishing it gets an `auth-required:` rejection, and a
// repost (kind 6 or 16) must not smuggle it inside its content
// either.
//
// Run it from the package root:
//
//   dart run example/nip70/kind1.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/protected.dart';

void main() {
  final claves = NostrKeys.generate();

  // A protected note carries the bare `["-"]` tag.
  final protegido = Event.create(
    claves,
    kind: 1,
    content: 'only I may publish this',
    tags: [
      ['-'],
    ],
  );
  print(
    'protected: ${isProtected(protegido)}, '
    'valid: ${protegido.validate() == null}',
  );

  // An ordinary note is not protected.
  final comun = Event.create(claves, kind: 1, content: 'plain note');
  print('plain note protected: ${isProtected(comun)}');

  // A repost embedding the protected event is caught as well.
  final repost = Event.create(
    claves,
    kind: 6,
    content: jsonEncode(protegido.toJson()),
    tags: [
      ['e', protegido.id],
    ],
  );
  print('repost embeds protected: ${repostEmbedsProtected(repost)}');
}
