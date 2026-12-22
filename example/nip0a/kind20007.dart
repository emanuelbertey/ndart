// NIP-0A (experimental, draft), kind 20007: PAKRR
// records for write relays.
//
// A pubkey's write relays travel as `_write` TXT records
// inside a signed DNS packet. The packet is signed
// through a kind 20007 event used as envelope: no tags,
// the DNS packet base64 in `content`. A relay only
// accepts and declares this while the operator enables
// it in relay.toml:
//
//   [server]
//   experimental = ["nip-0a"]
//
// With the flag on, the relay also answers as a local
// PAKRR gateway: PUT /<npub> stores a signed packet and
// GET /<npub> serves the newest one. It does not join
// the nostrline DHT.
//
// Run it from the package root:
//
//   dart run example/nip0a/kind20007.dart

import 'dart:convert';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/pakrr.dart';

void main() {
  final me = NostrKeys.generate();
  final dns = buildPakrrDnsPacket([
    'wss://relay.example.com/',
    'wss://otro.example.com/nostr',
  ]);
  final envelope = Event.create(
    me,
    kind: pakrrKind,
    content: base64Encode(dns),
  );
  print('envelope kind: ${envelope.kind}, tags: ${envelope.tags}');
  print('write relays: ${pakrrWriteRelays(dns)}');
}
