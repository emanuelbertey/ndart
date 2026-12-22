// NIP-29, kind 9021: join a group.
//
// A user who wants in publishes kind 9021 (`group-join`) with
// the `h` tag naming the group. Open groups accept it as is;
// a closed group only accepts it with a `code` tag carrying a
// valid, unused invite code (created with kind 9009), which
// the relay then marks as used. The join request itself is
// not stored: on success the relay signs its own kind 9000
// put-user event, and that is the canonical membership record.
//
// Run it from the package root:
//
//   dart run example/nip29/kind9021.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final ana = NostrKeys.generate();

  // Joining the open group "club": just the `h` tag.
  final joinAbierto = Event.create(
    ana,
    kind: 9021,
    content: '',
    tags: [
      ['h', 'club'],
    ],
  );
  print(
    'open join kind: ${joinAbierto.kind}, '
    'valid: ${joinAbierto.validate() == null}',
  );

  // Joining a closed group needs the invite code in a `code`
  // tag; the relay checks its hash and consumes the invite.
  final joinCerrado = Event.create(
    ana,
    kind: 9021,
    content: '',
    tags: [
      ['h', 'club'],
      ['code', 'secreto-123'],
    ],
  );
  print('closed join tags: ${joinCerrado.tags}');
}
