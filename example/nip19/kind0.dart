// NIP-19, kind 0: sharing a profile as "npub" and
// "nprofile".
//
// A kind 0 event is the profile metadata. On the wire the
// author is plain hex, but people share the bech32 forms:
// "npub" carries just the public key, while "nprofile" adds
// relay hints so another client knows where to fetch that
// kind 0 from. Both decode back to the same key.
//
// Run it from the package root:
//
//   dart run example/nip19/kind0.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip19.dart';

void main() {
  final ana = NostrKeys.generate();
  final profile = Event.create(
    ana,
    kind: 0,
    content: '{"name":"ana"}',
    tags: [],
  );
  print('kind 0 author: ${profile.pubkey}');

  // Bare form: only the key, no hints.
  final npub = encodeNpub(ana.publicKey);
  print('npub: $npub');

  // Compound form: the key plus where to find the profile.
  final nprofile = encodeNprofile(
    ana.publicKey,
    relays: ['wss://relay.ejemplo.com'],
  );
  print('nprofile: $nprofile');

  // Decoding either form gives the key back; the nprofile
  // also returns the relay hints.
  final fromNpub = decodeNip19(npub);
  print('npub type: ${fromNpub.tipo}');
  print('npub key matches: ${fromNpub.especial == ana.publicKey}');
  final fromNprofile = decodeNip19(nprofile);
  print('nprofile type: ${fromNprofile.tipo}');
  print('nprofile key matches: ${fromNprofile.especial == ana.publicKey}');
  print('nprofile relays: ${fromNprofile.relays}');
}
