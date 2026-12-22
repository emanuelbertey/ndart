// NIP-75, kind 9041: a zap goal (fundraising).
//
// The goal is a regular event whose content describes what
// is being funded. People fund it by zapping the event
// itself; the 9735 zap receipts point back at it with an
// `e` tag, and clients tally them on the relays named in
// the `relays` tag. That is why `amount` (the target, in
// millisats) and `relays` are both required: a goal with
// no relays cannot be tallied. `closed_at`, `image` and
// `summary` are optional. An addressable event can link
// back to its goal with a `goal` tag holding this event's
// id.
//
// This example builds a valid kind 9041 event and one
// without the `relays` tag, and shows the relay-side
// validation helper accepting the first and explaining why
// the second is rejected.
//
// Run it from the package root:
//
//   dart run example/nip75/kind9041.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/zap_target.dart';

void main() {
  final author = NostrKeys.generate();

  final valid = Event.create(
    author,
    kind: kindZapTarget,
    content: 'Help us print the community zine.',
    tags: [
      // The target: 500000 millisats = 500 sats.
      ['amount', '500000'],
      // Where the zap receipts are sent and counted.
      ['relays', 'wss://relay.ejemplo.com'],
      ['summary', 'Printing costs for the zine.'],
    ],
  );
  // Null means well formed (or not a NIP-75 kind).
  print('zap goal event id: ${valid.id}');
  print(
    'valid event rejected for: '
    '${invalidZapTargetReason(valid)}',
  );

  final invalid = Event.create(
    author,
    kind: kindZapTarget,
    content: 'Help us print the community zine.',
    tags: [
      ['amount', '500000'],
      // No `relays` tag: nobody could tally the zaps.
    ],
  );
  print(
    'invalid event rejected for: '
    '${invalidZapTargetReason(invalid)}',
  );
}
