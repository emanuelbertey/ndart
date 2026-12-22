// NIP-40, kind 1: an expiring note.
//
// Any event may carry an `expiration` tag with a Unix
// timestamp in seconds: after that moment relays should
// stop serving it and may delete it. An event published
// already expired, or with a malformed tag, is rejected.
// At the exact expiration second the event is still alive;
// it expires from the next second on. With several
// `expiration` tags, the earliest one wins.
//
// This example builds a note that expires in an hour, one
// with no expiration, one already expired, and one with a
// broken tag, and shows how each parses.
//
// Run it from the package root:
//
//   dart run example/nip40/kind1.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/expiration.dart';

void main() {
  final ana = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A note that lives for one hour.
  final hour = now + 3600;
  final note = Event.create(
    ana,
    kind: 1,
    content: 'See you for an hour',
    createdAt: now,
    tags: [
      ['expiration', '$hour'],
    ],
  );
  final parsed = Expiration.fromEvent(note);
  print('expires at: ${parsed.timestamp}');
  print('expired now: ${parsed.expired}');
  print('alive at the exact second: ${!parsed.expiredAt(hour)}');
  print('expired one second later: ${parsed.expiredAt(hour + 1)}');

  // No tag: the event never expires.
  final forever = Event.create(
    ana,
    kind: 1,
    content: 'Forever',
    createdAt: now,
  );
  print('no expiration: ${Expiration.fromEvent(forever).timestamp}');

  // Already expired when published: the relay rejects it.
  final dead = Event.create(
    ana,
    kind: 1,
    content: 'Too late',
    createdAt: now,
    tags: [
      ['expiration', '${now - 10}'],
    ],
  );
  print('already expired: ${Expiration.fromEvent(dead).expired}');

  // A malformed tag is an error, and the relay rejects it
  // instead of guessing a date.
  final broken = Event.create(
    ana,
    kind: 1,
    content: 'Broken tag',
    createdAt: now,
    tags: [
      ['expiration', 'tomorrow'],
    ],
  );
  print('malformed: ${Expiration.fromEvent(broken).error}');
}
