// NIP-29, kind 39003: supported group roles.
//
// Kind 39003 (`group-roles`) is signed by the relay alongside
// the kind 39000 metadata. Its `d` tag names the group and
// each `role` tag names a role this relay supports, with a
// short description of what that role may do. Clients read it
// to know which roles exist before an admin assigns one with
// kind 9000; the admins themselves are listed in kind 39001.
//
// Run it from the package root:
//
//   dart run example/nip29/kind39003.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  // The relay publishes the roles it supports for group
  // "club": admins manage everything, moderators only delete.
  final relay = NostrKeys.generate();
  final roles = Event.create(
    relay,
    kind: 39003,
    content: 'roles supported by this relay',
    tags: const [
      ['d', 'club'],
      ['role', 'admin', 'manages the group, members and metadata'],
      ['role', 'moderator', 'may only delete group events'],
    ],
  );
  print(
    'group-roles kind: ${roles.kind}, '
    'valid: ${roles.validate() == null}',
  );

  // Each role tag carries the role name and its description.
  for (final tag in roles.tags.where((t) => t.first == 'role')) {
    print('${tag[1]}: ${tag[2]}');
  }
}
