// NIP-01, kind 1: a short text note, the basic Nostr post.
//
// This example creates a throwaway key pair, builds and
// signs a kind 1 event with it, validates the event the
// same way the relay does, and prints the JSON a client
// would send inside an ["EVENT", ...] message.
//
// Run it from the package root:
//
//   dart run example/nip01/kind1.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';

void main() {
  // A fresh key pair. In a real client the private key is
  // stored by the user and never sent anywhere.
  final claves = ClavesNostr.generar();

  // Event.create fills in created_at, computes the id as
  // the SHA-256 of the NIP-01 serialization, and signs it.
  // Tags are optional; a "t" tag marks a hashtag topic.
  final nota = Event.create(
    claves,
    kind: 1,
    content: 'Hello from ndart!',
    tags: [
      ['t', 'ndart'],
    ],
  );

  // Full validation: format, id hash and Schnorr signature.
  // It returns null when the event is valid.
  final motivo = nota.validate();
  print('valid: ${motivo == null}');
  print('id: ${nota.id}');
  print('pubkey: ${nota.pubkey}');
  print(const JsonEncoder.withIndent('  ').convert(nota.toJson()));
}
