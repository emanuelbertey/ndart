// NIP-29, kind 9001: removing a member from a group.
//
// Kind 9001 (`remove-user`) is the counterpart of kind 9000:
// an admin signs it with an `h` tag naming the group and a
// `p` tag naming the user to remove. The relay stores it in
// the group's canonical moderation sequence and republishes
// the rebuilt member list as kind 39002. Even in a private
// group, the removed user still receives this event (the
// broadcast gate in `group_gate.dart` lets the target of a
// 9000/9001 through), so their client learns about the
// removal instead of silently going deaf.
//
// Run it from the package root:
//
//   dart run example/nip29/kind9001.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip29_group.dart';

void main() {
  final admin = NostrKeys.generate();
  final member = NostrKeys.generate();

  // The admin removes the member from group "club".
  final removeUser = Event.create(
    admin,
    kind: 9001,
    content: '',
    tags: [
      ['h', 'club'],
      ['p', member.publicKey],
    ],
  );
  print(
    'remove-user kind: ${removeUser.kind}, '
    'valid: ${removeUser.validate() == null}',
  );

  // The tag helpers read the group id and the removed user
  // back out of the event.
  print('group: ${groupTagValue(removeUser, 'h')}');
  print('removed: ${groupTagValue(removeUser, 'p') == member.publicKey}');
}
