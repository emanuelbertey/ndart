// NIP-29, kind 39000: group metadata.
//
// Kind 39000 (`group-metadata`) is signed by the relay and
// carries the group's current metadata in tags: `d` with the
// group id, fields such as `name` and `about`, flags such as
// `private` or `closed`, and optionally `supported_kinds`.
//
// The relay rebuilds each group's state by replaying its
// moderation sequence; applying a metadata event replaces
// the fields, flags and supported kinds wholesale (whatever
// is absent in the event is removed).
//
// Run it from the package root:
//
//   dart run example/nip29/kind39000.dart

import 'package:ndart/keys.dart';
import 'package:ndart/group_state.dart';
import 'package:ndart/event.dart';

void main() {
  // The relay signs the metadata event for group "club".
  final relay = NostrKeys.generate();
  final metadata = Event.create(
    relay,
    kind: 39000,
    content: '',
    tags: const [
      ['d', 'club'],
      ['name', 'Club'],
      ['about', 'A private club'],
      ['private'],
      ['supported_kinds', '9', '11'],
    ],
  );
  print(
    'group-metadata kind: ${metadata.kind}, '
    'valid: ${metadata.validate() == null}',
  );

  // Applying it fills the rebuilt group state.
  final estado = GroupState('club')..exists = true;
  applyGroupMetadata(estado, metadata);
  print(
    'name: ${estado.fields['name']}, '
    'private: ${estado.isPrivate}, '
    'supported kinds: ${estado.supportedKinds}',
  );

  // A later metadata event without `private` drops the flag:
  // the state always mirrors the latest metadata exactly.
  final abierta = Event.create(
    relay,
    kind: 39000,
    content: '',
    tags: const [
      ['d', 'club'],
      ['name', 'Club'],
    ],
  );
  applyGroupMetadata(estado, abierta);
  print(
    'after reopening, private: ${estado.isPrivate}, '
    'supported kinds: ${estado.supportedKinds}',
  );
}
