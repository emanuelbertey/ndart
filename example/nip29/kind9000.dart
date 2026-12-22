// NIP-29, kind 9000: adding a member to a group.
//
// Kind 9000 (`put-user`) is a moderation event: an admin
// signs it with an `h` tag naming the group and a `p` tag
// naming the user, optionally followed by role names such
// as `admin` or `moderator`. The relay stores it in the
// group's canonical moderation sequence and republishes the
// rebuilt member list as kind 39002. The same kind is what
// the relay itself emits when a join request (9021) is
// accepted, so the sequence stays the single source of
// truth.
//
// Importing `nip29_group.dart` brings in the whole group
// feature at once (state, caches, validation, tag helpers).
//
// Run it from the package root:
//
//   dart run example/nip29/kind9000.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip29_group.dart';

void main() {
  final admin = NostrKeys.generate();
  final member = NostrKeys.generate();

  // The admin adds the member to group "club" as moderator.
  final putUser = Event.create(
    admin,
    kind: 9000,
    content: '',
    tags: [
      ['h', 'club'],
      ['p', member.publicKey, 'moderator'],
    ],
  );
  print(
    'put-user kind: ${putUser.kind}, '
    'valid: ${putUser.validate() == null}',
  );

  // The tag helpers read the group id and the member entry
  // back out of the event.
  print('group: ${groupTagValue(putUser, 'h')}');
  print('member tags: ${groupTags(putUser, 'p')}');
}
