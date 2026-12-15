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

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nip44.dart';

void main() {
  final ana = ClavesNostr.generar(); // recipient
  final beto = ClavesNostr.generar(); // real author
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // Rumor: the unsigned inner message.
  final rumor = Evento.crear(
    beto,
    kind: 14,
    content: 'hello ana',
    createdAt: now,
    tags: [
      ['p', ana.publica],
    ],
  ).aJson()
    ..remove('sig');

  // Seal: kind 13, signed by Beto, no tags, rumor encrypted
  // for Ana with NIP-44.
  final seal = Evento.crear(
    beto,
    kind: 13,
    content: cifrarParaNip44(jsonEncode(rumor), beto.privada, ana.publica),
    createdAt: now - 3600,
  );

  print('seal kind: ${seal.kind}, tags: ${seal.tags}');
  print('payload shape valid: ${esPayloadNip44Valido(seal.content)}');

  // Ana opens the seal and reaches the rumor.
  final opened =
      jsonDecode(descifrarDeNip44(seal.content, ana.privada, seal.pubkey))
          as Map;
  print('rumor kind: ${opened['kind']}, content: ${opened['content']}');
}
