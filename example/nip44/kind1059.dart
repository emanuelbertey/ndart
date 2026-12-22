// NIP-44, kind 1059: the gift wrap content.
//
// A kind 1059 gift wrap (NIP-59) carries a sealed event as
// its content, encrypted with NIP-44 v2 for the recipient.
// Inside NIP-44 the actual cipher is ChaCha20 (RFC 8439),
// with a key and nonce derived per message from the ECDH
// conversation key; the relay only ever sees the base64
// payload and cannot read it.
//
// This example encrypts a short text for a recipient and
// decrypts it back with the recipient's key, which is the
// same round trip a gift wrap content goes through.
//
// Run it from the package root:
//
//   dart run example/nip44/kind1059.dart

import 'package:ndart/keys.dart';
import 'package:ndart/nip44.dart';

void main() {
  final sender = NostrKeys.generate();
  final recipient = NostrKeys.generate();

  // The payload that would sit in the kind 1059 content.
  final payload = encryptForNip44(
    'hola',
    sender.privateKey,
    recipient.publicKey,
  );
  print('payload: $payload');
  print('valid payload: ${isValidNip44Payload(payload)}');

  // Only the recipient (or the sender) can open it.
  final opened = decryptFromNip44(
    payload,
    recipient.privateKey,
    sender.publicKey,
  );
  print('opened: $opened');
}
