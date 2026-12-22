// NIP-09, kind 5: an event deletion request.
//
// A kind 5 event asks relays to delete earlier events by
// the same author. It references them with "e" tags (by id)
// and/or "a" tags (by addressable coordinate), and may carry
// a "k" tag naming the kind being deleted. The content is
// an optional human-readable reason.
//
// This example signs a note, then signs a kind 5 asking for
// that note and for an addressable article to be deleted,
// parses the request back with Deletion.fromEvent, and
// prints both. In ndart the relay applies it through
// SqliteStore.applyDeletion.
//
// Run it from the package root:
//
//   dart run example/nip09/kind5.dart

import 'dart:convert';

import 'package:ndart/deletion.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  // A fresh key pair. Only the author of an event can ask
  // for it to be deleted, so both events share this key.
  final claves = NostrKeys.generate();

  final nota = Event.create(
    claves,
    kind: 1,
    content: 'A note I will ask to delete.',
  );

  // The deletion request: "e" points at the note id, "k"
  // says the deleted kind is 1, and "a" points at the
  // author's addressable article by its coordinate.
  final borrado = Event.create(
    claves,
    kind: 5,
    content: 'Deleting my own note.',
    tags: [
      ['e', nota.id],
      ['k', '1'],
      ['a', '30023:${claves.publicKey}:my-article'],
    ],
  );

  print('note id: ${nota.id}');
  print('deletion valid: ${borrado.validate() == null}');

  // Parsing it back: ids from the "e" tags, coordinates
  // from the "a" tags. Malformed tags would be ignored.
  final pedido = Deletion.fromEvent(borrado);
  print('ids to delete: ${pedido.ids}');
  for (final c in pedido.coordinates) {
    print(
      'coordinate: kind ${c.kind}, d "${c.d}", '
      'addressable: ${c.isAddressable}',
    );
  }
  print(const JsonEncoder.withIndent('  ').convert(borrado.toJson()));
}
