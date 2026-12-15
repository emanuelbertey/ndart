// NIP-11: the relay information document, and the NIPs
// this relay declares in it.
//
// NIP-11 defines no event kind of its own; a client asks
// the relay over HTTP with an `Accept:
// application/nostr+json` header and gets back a JSON
// document whose `supported_nips` field lists the numeric
// NIPs it supports (kind 1 notes among them, via NIP-01).
// Letter extensions such as B7 cannot go in that numeric
// list, so ndart keeps them in a separate constant instead
// of faking a number for them.
//
// This example reads both lists from the package and
// builds the `supported_nips` part of the document the
// same way the relay serves it.
//
// Run it from the package root:
//
//   dart run example/nip11/kind1.dart

import 'dart:convert';

import 'package:ndart/nips_soportados.dart';

void main() {
  // The numeric list goes straight into the NIP-11
  // document; the relay serves exactly this value.
  final info = <String, Object?>{
    'supported_nips': nipsSoportados,
  };
  print('declared numeric NIPs: ${nipsSoportados.length}');
  print('kind 1 notes supported (NIP-01): '
      '${nipsSoportados.contains(1)}');
  print('info document: ${jsonEncode(info)}');

  // Letter extensions are declared separately, never as
  // invented numbers inside supported_nips.
  print('declared letter extensions: '
      '${extensionesNipSoportadas.join(', ')}');
}
