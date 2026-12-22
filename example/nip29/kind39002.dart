// NIP-29, kind 39002: group members.
//
// Kind 39002 (`group-members`) is signed by the relay and
// lists the group's current members, one `p` tag per member
// pubkey, next to the `d` tag with the group id. Membership
// is what decides visibility: a private group's messages and
// a hidden group's metadata are only served to members.
//
// Run it from the package root:
//
//   dart run example/nip29/kind39002.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final relay = NostrKeys.generate();
  final ana = NostrKeys.generate();
  final beto = NostrKeys.generate();

  // The relay publishes who belongs to group "club".
  final miembros = Event.create(
    relay,
    kind: 39002,
    content: '',
    tags: [
      ['d', 'club'],
      ['p', ana.publicKey],
      ['p', beto.publicKey],
    ],
  );
  print(
    'group-members kind: ${miembros.kind}, '
    'valid: ${miembros.validate() == null}',
  );

  // Reading it back: the members are the `p` tag values.
  final lista = [
    for (final t in miembros.tags)
      if (t.length >= 2 && t[0] == 'p') t[1],
  ];
  print(
    'members: ${lista.length}, '
    'ana is a member: ${lista.contains(ana.publicKey)}',
  );
}
