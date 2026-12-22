// NIP-29, kind 9: group chat message.
//
// A kind 9 (`group-chat-message`) event belongs to a group
// through its `h` tag. Before accepting it, the relay checks
// that it is not a late publication (created_at at most 2
// hours old, at most 15 minutes in the future) and, for the
// relay-signed kind 39000 metadata, that fields such as
// `picture` hold valid values. Each check returns a rejection
// reason, or null when the event passes.
//
// Run it from the package root:
//
//   dart run example/nip29/kind9.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/group_validation.dart';

void main() {
  final member = NostrKeys.generate();
  final message = Event.create(
    member,
    kind: 9,
    content: 'hello group',
    tags: const [
      ['h', 'club'],
    ],
  );
  print(
    'group-chat-message kind: ${message.kind}, '
    'valid: ${message.validate() == null}',
  );

  // A fresh message passes the timestamp check; one created
  // three hours ago is rejected as a late publication.
  print('fresh: ${invalidLateGroupReason(message)}');
  final late = Event.create(
    member,
    kind: 9,
    content: 'old news',
    tags: const [
      ['h', 'club'],
    ],
    createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3 * 3600,
  );
  print('late: ${invalidLateGroupReason(late)}');

  // The relay-signed metadata is checked too: a `picture`
  // that is not an http(s) URL is rejected.
  final relay = NostrKeys.generate();
  final metadata = Event.create(
    relay,
    kind: 39000,
    content: '',
    tags: const [
      ['d', 'club'],
      ['picture', 'not-a-url'],
    ],
  );
  print('metadata: ${invalidGroupMetadataReason(metadata)}');
}
