// NIP-01, kind 0: profile metadata, signed with a key pair.
//
// A kind 0 event carries the author's profile as JSON in
// `content` (name, about, picture, ...). It is replaceable:
// a newer kind 0 from the same author replaces the old one,
// so editing a profile is just publishing a new kind 0.
//
// This example is really about the keys behind it: it
// generates a fresh pair, restores the same identity from
// the stored private key, signs a kind 0 with the restored
// pair, and validates the event the way the relay does.
//
// Run it from the package root:
//
//   dart run example/nip01/kind0.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  // A fresh identity. `publica` is what the world sees;
  // `privada` stays with the owner and is never sent.
  final claves = NostrKeys.generate();
  print('pubkey: ${claves.publicKey}');

  // Restoring from the stored private key derives the same
  // public key, so the identity survives restarts.
  final restored = NostrKeys.fromPrivateKey(claves.privateKey);
  print(
    'same identity after restore: '
    '${restored.publicKey == claves.publicKey}',
  );

  // Sign the profile. Event.create computes the id and
  // BIP-340-signs it with the private key.
  final profile = Event.create(
    restored,
    kind: 0,
    content: jsonEncode({
      'name': 'ana',
      'about': 'Testing ndart examples',
      'picture': 'https://example.com/ana.png',
    }),
  );
  print('kind ${profile.kind} id: ${profile.id}');
  print('sig: ${profile.sig}');

  // Full validation, signature included: null means valid.
  print('valid: ${profile.validate() == null}');
}
