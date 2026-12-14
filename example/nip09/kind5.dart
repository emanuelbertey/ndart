// NIP-09, kind 5: an event deletion request.
//
// A kind 5 event asks relays to delete earlier events by
// the same author. It references them with "e" tags (by id)
// and/or "a" tags (by addressable coordinate), and may carry
// a "k" tag naming the kind being deleted. The content is
// an optional human-readable reason.
//
// This example signs a note, then signs a kind 5 asking for
// that note to be deleted, and prints both. In ndart the
// relay applies it through AlmacenSqlite.aplicarBorrado.
//
// Run it from the package root:
//
//   dart run example/nip09/kind5.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  // A fresh key pair. Only the author of an event can ask
  // for it to be deleted, so both events share this key.
  final claves = ClavesNostr.generar();

  final nota = Evento.crear(
    claves,
    kind: 1,
    content: 'A note I will ask to delete.',
  );

  // The deletion request: "e" points at the note id and
  // "k" says the deleted kind is 1.
  final borrado = Evento.crear(
    claves,
    kind: 5,
    content: 'Deleting my own note.',
    tags: [
      ['e', nota.id],
      ['k', '1'],
    ],
  );

  print('note id: ${nota.id}');
  print('deletion valid: ${borrado.validar() == null}');
  print(const JsonEncoder.withIndent('  ').convert(borrado.aJson()));
}
