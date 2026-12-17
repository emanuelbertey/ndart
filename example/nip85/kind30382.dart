// NIP-85, kind 30382: trusted assertion about a user.
//
// A provider signs an addressable assertion whose "d" tag is
// the subject user's pubkey. Result tags carry the provider's
// measurements: "rank" (0-100), "followers", active hours
// (0-24), common topics in "t" tags, and so on. An optional
// "p" tag repeats the subject with a ws(s) relay hint. A
// newer assertion from the same provider with the same "d"
// replaces the old one.
//
// This example signs a kind 30382 assertion, checks it with
// invalidAssertionReason (the same validation ndart runs),
// and shows an out-of-range rank being rejected.
//
// Run it from the package root:
//
//   dart run example/nip85/kind30382.dart

import 'dart:convert';

import 'package:ndart/assertions.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final proveedor = NostrKeys.generate();
  final usuaria = NostrKeys.generate();

  final asercion = Event.create(
    proveedor,
    kind: 30382,
    content: '',
    tags: [
      ['d', usuaria.publicKey],
      ['p', usuaria.publicKey, 'wss://relay.ejemplo.com'],
      ['rank', '89'],
      ['followers', '1234'],
      ['active_hours_start', '9'],
      ['active_hours_end', '24'],
      ['t', 'bitcoin'],
      ['t', 'open source'],
    ],
  );

  print('event valid: ${asercion.validate() == null}');
  print('assertion valid: ${invalidAssertionReason(asercion) == null}');

  final fueraDeRango = Event.create(
    proveedor,
    kind: 30382,
    content: '',
    tags: [
      ['d', usuaria.publicKey],
      ['rank', '101'],
    ],
  );
  print('rank over 100 rejected: ${invalidAssertionReason(fueraDeRango)}');

  print(const JsonEncoder.withIndent('  ').convert(asercion.toJson()));
}
