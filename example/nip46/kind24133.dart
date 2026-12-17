// NIP-46, kind 24133: remote signing (bunker) request.
//
// The client signs with a throwaway key, encrypts the JSON-RPC
// request with NIP-44 to the signer's pubkey and p-tags the
// signer. The relay only routes it: it never decrypts, does
// not store the ephemeral event, and broadcasts it live only
// to the authenticated recipient. This example builds a real
// encrypted "connect" request and checks its shape with the
// same validation the relay runs on the way in.
//
// Run it from the package root:
//
//   dart run example/nip46/kind24133.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/remote_signing.dart';
import 'package:ndart/nip44.dart';

void main() {
  final cliente = ClavesNostr.generar(); // throwaway client key
  final firmante = ClavesNostr.generar(); // the bunker signer

  final pedido = Evento.crear(
    cliente,
    kind: kindRemoteSigning,
    content: cifrarParaNip44(
      jsonEncode({
        'id': 'req-1',
        'method': 'connect',
        'params': [firmante.publica, 'secret-1', 'sign_event:1'],
      }),
      cliente.privada,
      firmante.publica,
    ),
    tags: [
      ['p', firmante.publica],
    ],
  );

  print('kind: ${pedido.kind}');
  print('recipient is the signer: '
      '${remoteSigningRecipient(pedido) == firmante.publica}');
  // Null means well formed: NIP-44 payload, one p tag, no leaks.
  print('rejection reason: ${invalidRemoteSigningReason(pedido)}');
  print('filter asks for 24133: ${requestsRemoteSigning([24133])}');

  // The signer decrypts what the relay could not.
  final claro = descifrarDeNip44(
    pedido.content,
    firmante.privada,
    cliente.publica,
  );
  print('signer reads: $claro');
}
