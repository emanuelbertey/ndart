// NIP-65, kind 10002: the relay list.
//
// Kind 10002 is replaceable, so only the latest list per
// author is kept. Each relay is an `r` tag: the ws/wss
// URL and an optional marker, `read` or `write`; with no
// marker the relay is used for both. Clients read this
// list to know where to find the author's notes and
// where to send replies and mentions. The `content`
// stays empty and no relay may repeat, even disguised
// with a trailing slash or different host casing.
//
// This example builds a valid list and two rejected
// ones, checking each with the same validation the
// relay runs.
//
// Run it from the package root:
//
//   dart run example/nip65/kind10002.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay_list.dart';

void main() {
  final me = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // One relay for both directions, one write-only and
  // one read-only.
  final list = Event.create(
    me,
    kind: 10002,
    content: '',
    createdAt: now,
    tags: [
      ['r', 'wss://relay.example.com'],
      ['r', 'wss://expensive.example.com', 'write'],
      ['r', 'wss://nostr.example.com', 'read'],
    ],
  );
  print('relay list valid: ${invalidRelayListReason(list) == null}');
  print('normalized: ${urlRelayNormalized('wss://Relay.Example.com/')}');

  // The same relay twice, trailing slash included, is
  // not a valid list.
  final repeated = Event.create(
    me,
    kind: 10002,
    content: '',
    createdAt: now + 1,
    tags: [
      ['r', 'wss://relay.example.com'],
      ['r', 'wss://relay.example.com/'],
    ],
  );
  print('repeated relay rejected: ${invalidRelayListReason(repeated)}');

  // Relay URLs must be ws/wss, and the marker must be
  // read or write.
  final bad = Event.create(
    me,
    kind: 10002,
    content: '',
    createdAt: now + 2,
    tags: [
      ['r', 'https://relay.example.com'],
    ],
  );
  print('https relay rejected: ${invalidRelayListReason(bad)}');
}
