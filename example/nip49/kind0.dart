// NIP-49, kind 0: backing up the key that signs a profile
// as an `ncryptsec`.
//
// NIP-49 defines no event kind of its own; it defines how
// a private key is encrypted with a password for backup
// or transport between clients. The result is a bech32
// string starting with `ncryptsec1`. It is client-side
// library code: the relay never sees the private key or
// the password, and an ncryptsec should not be published
// to a relay.
//
// This example encrypts a freshly generated key, decrypts
// it back with the password, and signs a kind 0 profile
// with the recovered key to show it is the same identity.
// A wrong password is rejected by the Poly1305 tag.
//
// Run it from the package root:
//
//   dart run example/nip49/kind0.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/nip49.dart';

void main() {
  final keys = NostrKeys.generate();
  const password = 'correct horse battery staple';

  // Encrypt the raw 32-byte private key. logN 16 is the
  // default (64 MiB of scrypt work); the security byte 2
  // means no record is kept of how the key was handled.
  final backup = cifrarClavePrivadaNip49(
    hexToBytes(keys.privateKey),
    password,
  );
  print('ncryptsec prefix: ${backup.substring(0, 9)}');
  print('ncryptsec length: ${backup.length}');

  // The password recovers the same key, plus the security
  // byte and the logN that were used.
  final recovered = descifrarClavePrivadaNip49(backup, password);
  print('security byte: ${recovered.seguridad}');
  print('logN: ${recovered.logN}');
  final restored = NostrKeys.fromPrivateKey(bytesToHex(recovered.privateKey));
  print('same identity: ${restored.publicKey == keys.publicKey}');

  // The recovered key signs like any other key; a kind 0
  // profile is the usual first event for an identity.
  final profile = Event.create(
    restored,
    kind: 0,
    content: jsonEncode({'name': 'backup-example'}),
    tags: [],
  );
  print('kind 0 event id: ${profile.id}');
  print('kind 0 author matches: ${profile.pubkey == keys.publicKey}');

  // A wrong password fails the Poly1305 tag instead of
  // returning a wrong key.
  try {
    descifrarClavePrivadaNip49(backup, 'wrong password');
    print('wrong password accepted: true');
  } on FormatException catch (e) {
    print('wrong password rejected: ${e.message}');
  }
}
