// NIP-06, kind 0: deriving the key that signs a profile
// from a mnemonic phrase.
//
// NIP-06 defines no event kind of its own; it defines how
// a Nostr key is derived from a BIP39 mnemonic phrase
// along the BIP32 path m/44'/1237'/account'/0/0 (1237 is
// Nostr's coin type in SLIP-44). The spec marks it
// "unrecommended" (a bare nsec is preferred); it exists so
// a key derived this way can be recovered in another
// client. The relay never sees the phrase: derivation is
// client-side library code.
//
// This example derives the key for the spec's published
// 12-word test phrase (a public test vector, never use it
// for a real identity), shows its npub, and signs a kind 0
// profile event with it. A corrupted phrase is rejected
// before any derivation.
//
// Run it from the package root:
//
//   dart run example/nip06/kind0.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip06.dart';
import 'package:ndart/nip19.dart';

void main() {
  // Official NIP-06 test vector; public, not a real secret.
  const phrase =
      'leader monkey parrot ring guide accident '
      'before fence cannon height naive bean';

  // Account 0 is the default; the account index and an
  // optional passphrase each yield a different key.
  final derived = deriveNip06Key(phrase);
  print('public key: ${derived.publicKey}');
  print('npub: ${encodeNpub(derived.publicKey)}');

  // The derived private key signs like any other key; a
  // kind 0 profile is the usual first event for an identity.
  final keys = NostrKeys.fromPrivateKey(derived.privateKey);
  final profile = Event.create(
    keys,
    kind: 0,
    content: jsonEncode({'name': 'derived-example'}),
    tags: [],
  );
  print('kind 0 event id: ${profile.id}');
  print('kind 0 author matches: ${profile.pubkey == derived.publicKey}');

  // One changed word breaks the BIP39 checksum, so the
  // phrase is rejected instead of deriving a wrong key.
  try {
    deriveNip06Key(phrase.replaceAll('bean', 'zoo'));
    print('corrupted phrase accepted: true');
  } on FormatException catch (e) {
    print('corrupted phrase rejected: ${e.message}');
  }
}
