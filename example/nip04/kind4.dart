// NIP-04, kind 4: legacy encrypted direct message.
//
// Deprecated in favor of NIP-17, but old clients still send
// it. The content is AES-256-CBC ciphertext (ECDH shared
// secret) written as base64, then `?iv=`, then the base64
// 16-byte iv; author, recipient (`p` tag) and time stay in
// clear text, so this relay only serves kind 4 to its author
// or recipient authenticated with NIP-42. The relay never
// decrypts: it only validates the shape. Below, placeholder
// bytes stand in for the ciphertext a real client would
// produce, just to show that shape.
//
// Run it from the package root:
//
//   dart run example/nip04/kind4.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/mensaje_directo.dart';

void main() {
  final ana = ClavesNostr.generar();
  final beto = ClavesNostr.generar();

  // 32 bytes of "ciphertext" (a multiple of the 16-byte AES
  // block) and a 16-byte iv, both canonical base64.
  final payload = '${base64.encode(List.filled(32, 7))}'
      '?iv=${base64.encode(List.filled(16, 8))}';
  final dm = Evento.crear(
    ana,
    kind: kindMensajeDirecto,
    content: payload,
    tags: [
      ['p', beto.publica, 'wss://relay.example.com'],
    ],
  );
  print('kind: ${dm.kind}, recipient: '
      '${destinatarioMensajeDirecto(dm) == beto.publica}');
  print('valid: ${motivoMensajeDirectoInvalido(dm) == null}');

  // Clear-text content is not a NIP-04 payload: rejected.
  final claro = Evento.crear(
    ana,
    kind: kindMensajeDirecto,
    content: 'hola beto',
    tags: [
      ['p', beto.publica],
    ],
  );
  print('clear text: ${motivoMensajeDirectoInvalido(claro)}');
}
