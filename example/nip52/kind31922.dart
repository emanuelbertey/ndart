// NIP-52, kind 31922: a date-based (all-day) calendar
// event.
//
// Kind 31922 carries `start` and optional `end` as ISO
// YYYY-MM-DD dates, with `end` exclusive, plus a `d`
// identifier and a `title`. It is addressable, so a newer
// event with the same author, kind and `d` replaces the
// older one. Kind 31923 is the time-based variant with
// unix timestamps, 31924 is a calendar collection and
// 31925 is an RSVP.
//
// This example builds a valid kind 31922 event and one
// with an impossible date, and shows the relay-side
// validation helper accepting the first and explaining
// why the second is rejected.
//
// Run it from the package root:
//
//   dart run example/nip52/kind31922.dart

import 'package:ndart/calendar.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final claves = NostrKeys.generate();

  final valid = Event.create(
    claves,
    kind: 31922,
    content: 'Bring a chair',
    tags: [
      ['d', 'picnic-1'],
      ['title', 'Picnic'],
      ['start', '2027-01-15'],
      // `end` is exclusive: this is a one-day event.
      ['end', '2027-01-16'],
      ['location', 'Park'],
      ['t', 'picnic'],
    ],
  );
  // Null means well formed (or not a calendar kind).
  print(
    'valid event rejected for: '
    '${invalidCalendarReason(valid)}',
  );

  final invalid = Event.create(
    claves,
    kind: 31922,
    content: '',
    tags: [
      ['d', 'picnic-2'],
      ['title', 'Picnic'],
      // February 30 does not exist.
      ['start', '2027-02-30'],
    ],
  );
  print(
    'invalid event rejected for: '
    '${invalidCalendarReason(invalid)}',
  );
}
