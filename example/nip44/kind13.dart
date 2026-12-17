// NIP-44, kind 13: the seal content.
//
// A kind 13 seal (NIP-59) is signed by the real author, has
// no tags, and its content is the inner rumor encrypted with
// NIP-44 v2 for the recipient. Only the recipient can open
// it; anyone else, relay included, sees an opaque base64
// payload.
//
// This example seals a short rumor, checks the payload shape
// the way a relay would, and opens it as the recipient.
//
// Run it from the package root:
//
//   dart run example/nip44/kind13.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';

void main() {
  final ana = NostrKeys.generate(); // recipient
  final beto = NostrKeys.generate(); // real author
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // Rumor: the unsigned inner message.
  final rumor = Event.create(
    beto,
    kind: 14,
    content: 'hello ana',
    createdAt: now,
    tags: [
      ['p', ana.publicKey],
    ],
  ).toJson()
    ..remove('sig');

  // Seal: kind 13, signed by Beto, no tags, rumor encrypted
  // for Ana with NIP-44.
  final seal = Event.create(
    beto,
    kind: 13,
    content: cifrarParaNip44(jsonEncode(rumor), beto.privateKey, ana.publicKey),
    createdAt: now - 3600,
  );

  print('seal kind: ${seal.kind}, tags: ${seal.tags}');
  print('payload shape valid: ${esPayloadNip44Valido(seal.content)}');

  // Ana opens the seal and reaches the rumor.
  final opened =
      jsonDecode(descifrarDeNip44(seal.content, ana.privateKey, seal.pubkey))
          as Map;
  print('rumor kind: ${opened['kind']}, content: ${opened['content']}');
}
