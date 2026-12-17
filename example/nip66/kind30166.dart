// NIP-66, kind 30166: relay discovery.
//
// A monitor publishes one addressable kind 30166 event
// per relay it checks: the `d` tag is the relay URL, so
// only the latest report per monitor and relay is kept.
// Tags carry what the monitor measured: rtt-open/read/
// write in milliseconds, `n` for the network, `N` for
// each supported NIP, `R` for requirements (`!payment`
// means no payment required), `k` for accepted kinds
// (`!4` means rejected), `T` for the relay type, `t` for
// topics and `g` for the geohash. The content is empty
// or the relay's NIP-11 JSON document. Clients decide
// which monitors to trust; the relay only stores and
// serves these events.
//
// This example builds a valid discovery event and two
// rejected ones, checking each with the same validation
// the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip66/kind30166.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/relay_monitoring.dart';

void main() {
  final monitor = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A full report, with the relay's NIP-11 document as
  // content.
  final discovery = Evento.crear(monitor,
      kind: 30166,
      createdAt: now,
      content: jsonEncode({
        'name': 'example relay',
        'supported_nips': [1, 40],
      }),
      tags: [
        ['d', 'wss://relay.example.com'],
        ['n', 'clearnet'],
        ['N', '1'],
        ['N', '40'],
        ['R', '!payment'],
        ['R', 'auth'],
        ['k', '1'],
        ['k', '!4'],
        ['T', 'PrivateInbox'],
        ['t', 'nostr'],
        ['g', 'ww8p1r4t8'],
        ['rtt-open', '234'],
        ['rtt-read', '120'],
      ]);
  print('discovery valid: '
      '${invalidRelayMonitoringReason(discovery) == null}');

  // Without the single `d` tag there is no relay to
  // attach the report to.
  final noRelay = Evento.crear(monitor,
      kind: 30166,
      content: '',
      createdAt: now + 1,
      tags: [
        ['n', 'clearnet'],
      ]);
  print('missing d rejected: ${invalidRelayMonitoringReason(noRelay)}');

  // Round-trip times are integer milliseconds.
  final badRtt = Evento.crear(monitor,
      kind: 30166,
      content: '',
      createdAt: now + 2,
      tags: [
        ['d', 'wss://relay.example.com'],
        ['rtt-open', 'fast'],
      ]);
  print('bad rtt rejected: ${invalidRelayMonitoringReason(badRtt)}');
}
