// NIP-29, kind 39005: pinned group events.
//
// Kind 39005 (`group-pinned-events`) is signed by the relay
// alongside the kind 39000 metadata. Its `d` tag names the
// group and each `e` (or `a`) tag names one pinned event, in
// pin order. An admin sets the list with kind 9010; the relay
// republishes it as 39005 so clients can read the current
// pins without replaying the moderation sequence.
//
// Run it from the package root:
//
//   dart run example/nip29/kind39005.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/group_tags.dart';

void main() {
  // A member posts the message that will be pinned.
  final member = NostrKeys.generate();
  final message = Event.create(
    member,
    kind: 9,
    content: 'welcome to the club',
    tags: const [
      ['h', 'club'],
    ],
  );

  // The relay publishes the pinned list for group "club".
  final relay = NostrKeys.generate();
  final pins = Event.create(
    relay,
    kind: 39005,
    content: '',
    tags: [
      ['d', 'club'],
      ['e', message.id],
    ],
  );
  print(
    'group-pinned-events kind: ${pins.kind}, '
    'valid: ${pins.validate() == null}',
  );

  // The group id is the first `d` value, and every pinned
  // event is one `e` tag.
  print('group: ${groupTagValue(pins, 'd')}');
  for (final tag in groupTags(pins, 'e')) {
    print('pinned: ${tag[1]}');
  }
}
