// NIP-29, kind 39001: group admins.
//
// Kind 39001 (`group-admins`) is signed by the relay and
// lists the group's admins: a `d` tag with the group id and
// one `p` tag per admin, with their role as the third item.
// The relay rebuilds it from the moderation sequence (kinds
// 9000/9001 with roles) and republishes it whenever the admin
// set changes. For a hidden group this metadata (kinds
// 39000-39005) is not served to non-members: the SQL gate in
// `sqlite_gates.dart` filters it out of query results.
//
// Run it from the package root:
//
//   dart run example/nip29/kind39001.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final relay = NostrKeys.generate();
  final admin = NostrKeys.generate();

  // The relay publishes the admin list for group "club".
  final admins = Event.create(
    relay,
    kind: 39001,
    content: '',
    tags: [
      ['d', 'club'],
      ['p', admin.publicKey, 'admin'],
    ],
  );
  print(
    'group-admins kind: ${admins.kind}, '
    'valid: ${admins.validate() == null}',
  );

  // Each `p` tag names an admin pubkey and their role.
  for (final tag in admins.tags.where((t) => t.first == 'p')) {
    print(
      'admin role: ${tag[2]}, '
      'is the admin: ${tag[1] == admin.publicKey}',
    );
  }
}
