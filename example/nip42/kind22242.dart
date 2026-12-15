// NIP-42, kind 22242: AUTH event for relay authentication.
//
// When a relay needs to know who is on a connection, it
// sends ["AUTH", challenge] with a random challenge string.
// The client answers ["AUTH", event] where the event is a
// signed kind 22242 with a ["relay", url] tag naming the
// relay and a ["challenge", challenge] tag echoing the
// challenge exactly, created recently. The event is not
// stored; it only proves control of the pubkey on that
// connection.
//
// This example signs such an event and checks it with
// validarAuth (the same validation ndart runs), then shows
// a wrong challenge and a stale event being rejected.
//
// Run it from the package root:
//
//   dart run example/nip42/kind22242.dart

import 'dart:convert';

import 'package:ndart/autenticacion.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

Evento authEvent(ClavesNostr keys, String challenge, {int? createdAt}) =>
    Evento.crear(
      keys,
      kind: 22242,
      content: '',
      createdAt: createdAt,
      tags: [
        ['relay', 'wss://relay.example.com'],
        ['challenge', challenge],
      ],
    );

void main() {
  final ana = ClavesNostr.generar();
  // In real use this string comes from the relay, per
  // connection; here it is fixed so the example is readable.
  const challenge = 'ejemplo-desafio-123';

  final auth = authEvent(ana, challenge);
  final result = validarAuth(auth, challenge);
  print('authenticated pubkey: ${result.pubkey}');
  print('matches signer: ${result.pubkey == ana.publica}');

  final wrong = validarAuth(authEvent(ana, 'otro-desafio'), challenge);
  print('wrong challenge rejected: ${wrong.error}');

  final staleAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3600;
  final stale = validarAuth(
    authEvent(ana, challenge, createdAt: staleAt),
    challenge,
  );
  print('stale AUTH rejected: ${stale.error}');

  print(const JsonEncoder.withIndent('  ').convert(auth.aJson()));
}
