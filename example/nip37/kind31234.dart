// NIP-37, kind 31234: an encrypted draft event.
//
// A draft is an unsigned event of another kind, JSON-encoded
// and NIP-44-encrypted to the author's own pubkey, carried
// in the `content` of a kind 31234 event. The `d` tag
// identifies the draft (publishing again with the same `d`
// replaces it), the required `k` tag names the drafted kind
// so clients can route it without decrypting, and a NIP-40
// `expiration` tag is recommended. Empty `content` signals
// that the draft was deleted. Drafts are private: a relay
// only accepts and serves them to their authenticated
// author (NIP-42), and never decrypts them.
//
// This example encrypts an article draft to its own author,
// validates the kind 31234 event with
// motivoBorradorInvalido, decrypts it back, and shows the
// empty-content deletion signal and a rejected plaintext
// draft.
//
// Run it from the package root:
//
//   dart run example/nip37/kind31234.dart

import 'dart:convert';

import 'package:ndart/borrador.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nip44.dart';

void main() {
  final claves = ClavesNostr.generar();
  final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The unsigned article being drafted, as JSON. It is only
  // ever stored encrypted to the author's own pubkey.
  final borradorJson = jsonEncode({
    'kind': 30023,
    'created_at': ahora,
    'tags': [
      ['d', 'my-article'],
      ['title', 'Not yet'],
    ],
    'content': 'Unpublished text.',
  });

  final borrador = Evento.crear(
    claves,
    kind: 31234,
    content: cifrarParaNip44(borradorJson, claves.privada, claves.publica),
    tags: [
      ['d', 'draft-1'],
      ['k', '30023'],
      ['expiration', '${ahora + 90 * 24 * 3600}'],
    ],
    createdAt: ahora,
  );

  print('is a NIP-37 kind: ${esBorrador(borrador.kind)}');
  print('draft valid: ${motivoBorradorInvalido(borrador) == null}');
  print('decrypts back: '
      '${descifrarDeNip44(borrador.content, claves.privada, claves.publica) == borradorJson}');

  // Deleting the draft: same `d`, empty content. Other
  // devices of the author read this as "draft deleted".
  final borrado = Evento.crear(
    claves,
    kind: 31234,
    content: '',
    tags: [
      ['d', 'draft-1'],
      ['k', '30023'],
    ],
    createdAt: ahora + 1,
  );
  print('deletion signal valid: '
      '${motivoBorradorInvalido(borrado) == null}');

  // Plaintext content would leak the draft, so it is
  // rejected with a reason.
  final enClaro = Evento.crear(
    claves,
    kind: 31234,
    content: borradorJson,
    tags: [
      ['d', 'draft-1'],
      ['k', '30023'],
    ],
    createdAt: ahora + 2,
  );
  print('plaintext rejected: ${motivoBorradorInvalido(enClaro)}');
}
