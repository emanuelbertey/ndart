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

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nip19.dart';

void main() {
  final ana = ClavesNostr.generar();
  final profile = Evento.crear(
    ana,
    kind: 0,
    content: '{"name":"ana"}',
    tags: [],
  );
  print('kind 0 author: ${profile.pubkey}');

  // Bare form: only the key, no hints.
  final npub = codificarNpub(ana.publica);
  print('npub: $npub');

  // Compound form: the key plus where to find the profile.
  final nprofile = codificarNprofile(
    ana.publica,
    relays: ['wss://relay.ejemplo.com'],
  );
  print('nprofile: $nprofile');

  // Decoding either form gives the key back; the nprofile
  // also returns the relay hints.
  final fromNpub = decodificarNip19(npub);
  print('npub type: ${fromNpub.tipo}');
  print('npub key matches: ${fromNpub.especial == ana.publica}');
  final fromNprofile = decodificarNip19(nprofile);
  print('nprofile type: ${fromNprofile.tipo}');
  print('nprofile key matches: ${fromNprofile.especial == ana.publica}');
  print('nprofile relays: ${fromNprofile.relays}');
}
