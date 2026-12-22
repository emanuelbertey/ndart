// NIP-07, kind 1: signing a note through a window.nostr
// signer without the page ever seeing the private key.
//
// NIP-07 defines no event kind of its own; it defines the
// `window.nostr` object a browser extension injects so a
// web page can ask for the user's pubkey and for signatures
// (getPublicKey / signEvent), plus optional nip04/nip44
// encrypt/decrypt. The private key stays inside the
// signer. Here LocalNostrWindow plays that signer role
// locally: BIP-340 signing and NIP-44 v2 encryption, with
// nip04 absent (null) because it is optional, deprecated,
// and this project has no AES in Dart.
//
// This example asks the signer for its pubkey, has it sign
// a kind 1 note handed over as the plain object a page
// would send, and round-trips a NIP-44 message to a second
// signer. The relay only ever receives the signed event.
//
// Run it from the package root:
//
//   dart run example/nip07/kind1.dart

import 'package:ndart/keys.dart';
import 'package:ndart/nip07.dart';

Future<void> main() async {
  // The page only ever holds the interface, never the keys.
  final NostrWindow signer = LocalNostrWindow(NostrKeys.generate());
  final pubkey = await signer.getPublicKey();
  print('public key: $pubkey');

  // signEvent takes the four spec fields; the signer adds
  // id, pubkey and sig. Extra fields a page might include
  // are ignored, and wrong types are rejected outright.
  final note = await signer.signEvent(
    UnsignedEvent.fromJson({
      'created_at': 1700000000,
      'kind': 1,
      'tags': [
        ['t', 'nostr'],
      ],
      'content': 'signed through window.nostr',
    }),
  );
  print('kind 1 event id: ${note.id}');
  print('author matches signer: ${note.pubkey == pubkey}');

  // nip44 is offered, nip04 is not: a page checks for null
  // before using either, exactly as the spec intends.
  print('nip04 offered: ${signer.nip04 != null}');
  final other = LocalNostrWindow(NostrKeys.generate());
  final otherPubkey = await other.getPublicKey();
  final sealed = await signer.nip44!.encrypt(otherPubkey, 'hola');
  print('nip44 round trip: ${await other.nip44.decrypt(pubkey, sealed)}');
}
