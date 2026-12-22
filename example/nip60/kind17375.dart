// NIP-60, kind 17375: the Cashu wallet event.
//
// The wallet state lives on relays NIP-44-encrypted to the
// owner's own key, so it follows them between apps. Inside
// the encryption go a `privkey` tag (a wallet-only key for
// P2PK/nutzaps, distinct from the Nostr identity) and one
// or more `mint` tags. Those tags are private: none of
// them may appear as public tags, and the content may
// never be plaintext, since it holds money or the key
// that unlocks it. Kind 17375 is replaceable: a newer
// wallet event replaces the older one.
//
// This example builds a valid kind 17375 event and one
// with the mint leaked as a public tag, and shows the
// relay-side validation helper accepting the first and
// explaining why the second is rejected.
//
// Run it from the package root:
//
//   dart run example/nip60/kind17375.dart

import 'dart:convert';

import 'package:ndart/cashu.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';

void main() {
  final claves = NostrKeys.generate();

  // The private tags, encrypted to the owner's own key.
  final walletTags = jsonEncode([
    ['privkey', 'ab' * 32],
    ['mint', 'https://mint.ejemplo.com'],
  ]);
  final valid = Event.create(
    claves,
    kind: kindCashuWallet,
    content: encryptForNip44(walletTags, claves.privateKey, claves.publicKey),
  );
  // Null means well formed (or not a NIP-60 kind).
  print('wallet event id: ${valid.id}');
  print(
    'valid event rejected for: '
    '${invalidCashuReason(valid)}',
  );

  final invalid = Event.create(
    claves,
    kind: kindCashuWallet,
    content: encryptForNip44(walletTags, claves.privateKey, claves.publicKey),
    // A public mint tag leaks what the encryption protects.
    tags: [
      ['mint', 'https://mint.ejemplo.com'],
    ],
  );
  print(
    'invalid event rejected for: '
    '${invalidCashuReason(invalid)}',
  );
}
