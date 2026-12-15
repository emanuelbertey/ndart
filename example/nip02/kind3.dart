// NIP-02, kind 3: the follow list.
//
// Kind 3 is replaceable, so only the latest list per
// author is kept. Each followed account is a `p` tag:
// the pubkey, an optional ws/wss relay hint where that
// account can be found, and an optional petname. The
// legacy `content` may hold a JSON object mapping relay
// URLs to read/write flags. A client builds its feed by
// taking the pubkeys from the list and sending a REQ
// with them as authors.
//
// This example builds a follow list with two accounts
// and the legacy relay map, plus a list that repeats a
// pubkey and one whose relay hint is not a ws/wss URL,
// both of which the relay rejects, checking each one
// with the same validation the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip02/kind3.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/contactos.dart';
import 'package:ndart/evento.dart';

void main() {
  final me = ClavesNostr.generar();
  final alice = ClavesNostr.generar();
  final bob = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A follow list: Alice with a relay hint and a
  // petname, Bob with neither, and the legacy relay
  // map in `content`.
  final list = Evento.crear(me,
      kind: 3,
      content: jsonEncode({
        'wss://relay.example.com': {'read': true, 'write': true},
      }),
      createdAt: now,
      tags: [
        ['p', alice.publica, 'wss://relay.example.com', 'alice'],
        ['p', bob.publica],
      ]);
  print('follow list valid: ${motivoContactosInvalido(list) == null}');

  // The same pubkey twice is not a valid list.
  final repeated =
      Evento.crear(me, kind: 3, content: '', createdAt: now + 1, tags: [
    ['p', alice.publica],
    ['p', alice.publica],
  ]);
  print('repeated pubkey rejected: ${motivoContactosInvalido(repeated)}');

  // A relay hint must be a ws/wss URL.
  final badHint =
      Evento.crear(me, kind: 3, content: '', createdAt: now + 2, tags: [
    ['p', bob.publica, 'https://relay.example.com'],
  ]);
  print('https relay hint rejected: ${motivoContactosInvalido(badHint)}');
}
