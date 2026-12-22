// NIP-29, kind 9002: editing a group's metadata.
//
// Kind 9002 (`edit-metadata`) is a moderation event: only
// an admin may sign it, and it carries the complete new
// metadata state (name, about, picture, flags such as
// `private`, `hidden`, `closed` or `restricted`), not a
// diff. The relay stores it in the group's canonical
// moderation sequence and republishes the rebuilt metadata
// as kind 39000. Like every special group event (kinds
// 9000-9022) it must carry exactly one `h` tag naming the
// group, and it always gets an OK reply, accepted or
// rejected with the reason.
//
// Run it from the package root:
//
//   dart run example/nip29/kind9002.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/group_moderation.dart';
import 'package:ndart/group_validation.dart';

void main() {
  final admin = NostrKeys.generate();

  final edit = Event.create(
    admin,
    kind: 9002,
    content: '',
    tags: const [
      ['h', 'club'],
      ['name', 'Club de ejemplo'],
      ['about', 'Un grupo de ejemplo'],
      ['private'],
    ],
  );
  print(
    'edit-metadata kind: ${edit.kind}, '
    'special group event: ${isSpecialGroupEvent(edit)}, '
    'metadata valid: ${invalidGroupMetadataReason(edit) == null}',
  );

  // A regular chat message is not a special group event:
  // the moderation handler leaves it to the normal path.
  final chat = Event.create(
    admin,
    kind: 9,
    content: 'hola',
    tags: const [
      ['h', 'club'],
    ],
  );
  print(
    'chat kind: ${chat.kind}, '
    'special group event: ${isSpecialGroupEvent(chat)}',
  );

  // An empty metadata field is rejected.
  final emptyName = Event.create(
    admin,
    kind: 9002,
    content: '',
    tags: const [
      ['h', 'club'],
      ['name', ''],
    ],
  );
  print('empty name: ${invalidGroupMetadataReason(emptyName)}');
}
