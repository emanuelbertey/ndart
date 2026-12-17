// NIP-43, kind 13534: the relay's member list.
//
// When a relay restricts access to members, NIP-43 lets it
// publish who those members are. The list is a replaceable
// kind 13534 event signed by the relay's own key (the same
// identity announced in its NIP-11 document), with one
// "member" tag per member and an optional role id as the
// third element of the tag. A "-" tag (NIP-70) marks it as
// protected, so clients must not re-publish it elsewhere.
//
// Clients only read this event; the relay signs, stores and
// broadcasts a fresh copy whenever membership changes.
// This example builds the same event ndart would publish,
// with throwaway keys standing in for the relay and a
// member, validates it, and prints its JSON.
//
// Run it from the package root:
//
//   dart run example/nip43/kind13534.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';

void main() {
  // In a running relay this is its persistent identity key;
  // here a fresh key pair stands in for it.
  final relay = ClavesNostr.generar();
  final member = ClavesNostr.generar();

  // The author is the relay, never the member. The role id
  // ("admin") refers to a kind 33534 role definition; omit
  // it for a member with no role.
  final list = Event.create(
    relay,
    kind: 13534,
    content: '',
    tags: [
      ['-'],
      ['member', member.publica, 'admin'],
    ],
  );

  // Full validation: format, id hash and Schnorr signature.
  // It returns null when the event is valid.
  final motivo = list.validate();
  print('valid: ${motivo == null}');
  print('relay pubkey: ${list.pubkey}');
  print(const JsonEncoder.withIndent('  ').convert(list.toJson()));
}
