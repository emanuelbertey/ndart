// NIP-62, kind 62: a request to vanish.
//
// A kind 62 event asks relays to delete everything by its
// author up to the event's created_at. It carries one or
// more "relay" tags naming where it applies; the special
// value "ALL_RELAYS" means every relay that receives it.
// A relay that the request applies to deletes the author's
// events (and gift wraps p-tagging them) and keeps a
// tombstone so older events cannot come back.
//
// This example signs a vanish request for one relay, checks
// with vanishApplies where it applies, and prints the event.
//
// Run it from the package root:
//
//   dart run example/nip62/kind62.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/vanish.dart';

void main() {
  final claves = NostrKeys.generate();

  // The vanish request: it applies only to the named relay.
  // Use ['relay', 'ALL_RELAYS'] to ask every relay instead.
  final vanish = Event.create(
    claves,
    kind: 62,
    content: 'Please delete everything I published here.',
    tags: [
      ['relay', 'wss://relay.example.com'],
    ],
  );

  print('vanish valid: ${vanish.validate() == null}');
  print('relays named: ${relaysVanish(vanish)}');
  print(
    'applies to relay.example.com: '
    '${vanishApplies(vanish, 'wss://relay.example.com')}',
  );
  print(
    'applies to other.example.com: '
    '${vanishApplies(vanish, 'wss://other.example.com')}',
  );
  print(const JsonEncoder.withIndent('  ').convert(vanish.toJson()));
}
