// NIP-61, kind 9321: a nutzap.
//
// A nutzap pays with Cashu proofs locked P2PK (pay to public
// key) to the recipient's NIP-60 wallet key, which they
// advertise in their kind 10019 info event together with
// the relays where they read nutzaps and the mints they
// accept. The payment itself is the receipt: whoever holds
// the wallet key redeems the proofs at the mint. The relay
// never talks to the mint; it only checks the shape, so a
// proof without a P2PK lock — spendable by anyone who reads
// it — or proofs locked to mixed keys are rejected instead
// of being stored as if they were redeemable money.
//
// This example builds a valid kind 9321 event and one whose
// proof has no P2PK lock, and shows the relay-side
// validation helper accepting the first and explaining why
// the second is rejected.
//
// Run it from the package root:
//
//   dart run example/nip61/kind9321.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nutzap.dart';

void main() {
  final sender = ClavesNostr.generar();
  final recipient = ClavesNostr.generar();
  // The recipient's wallet key from their 10019, never their
  // Nostr identity.
  final wallet = ClavesNostr.generar();

  String proof(String secret) => jsonEncode({
        'amount': 2,
        'id': '000a93d6f8a1d2c4',
        'secret': secret,
        'C': '02${'ab' * 32}',
      });
  final lockedSecret = jsonEncode([
    'P2PK',
    {'nonce': '11' * 32, 'data': '02${wallet.publica}'},
  ]);

  final valid = Evento.crear(
    sender,
    kind: kindNutzap,
    content: 'Thanks for this great idea.',
    tags: [
      ['proof', proof(lockedSecret)],
      ['unit', 'sat'],
      ['u', 'https://mint.ejemplo.com'],
      ['p', recipient.publica],
    ],
  );
  // Null means well formed (or not a NIP-61 kind).
  print('nutzap event id: ${valid.id}');
  print('valid event rejected for: '
      '${motivoNutzapInvalido(valid)}');

  final invalid = Evento.crear(
    sender,
    kind: kindNutzap,
    content: 'Thanks for this great idea.',
    tags: [
      // An unlocked secret: anyone reading the relay could
      // spend this proof.
      ['proof', proof('plain-secret')],
      ['u', 'https://mint.ejemplo.com'],
      ['p', recipient.publica],
    ],
  );
  print('invalid event rejected for: '
      '${motivoNutzapInvalido(invalid)}');
}
