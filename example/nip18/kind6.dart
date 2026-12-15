// NIP-18, kind 6: reposting a kind 1 note.
//
// A kind 6 repost names the reposted note in an `e` tag (with
// a relay URL as third element) and its author in a `p` tag.
// The `content` is the stringified JSON of the reposted event,
// so readers can show it even without fetching it; it may also
// be left empty. Kind 16 is the generic repost for any other
// kind and adds a `k` tag with the reposted kind. A `q` tag
// on any event is a quote repost: it points at the quoted
// event or coordinate, with an optional relay hint and author.
//
// The relay validates the shape and, when JSON is embedded,
// that it really is the declared event (id and signature
// verify and match the `e`/`p`/`k` tags). Valid reposts are
// stored, broadcast and filtered by `#e`/`#p`/`#k`/`#a`/`#q`.
//
// Run it from the package root:
//
//   dart run example/nip18/kind6.dart

import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/repost.dart';

void main() {
  final autora = ClavesNostr.generar();
  final lector = ClavesNostr.generar();
  final nota = Evento.crear(autora, kind: 1, content: 'hola');

  // Reposting the note, embedding its full JSON in content.
  final repost = Evento.crear(
    lector,
    kind: 6,
    content: jsonEncode(nota.aJson()),
    tags: [
      ['e', nota.id, 'wss://relay.example.com'],
      ['p', nota.pubkey],
    ],
  );
  print('repost: ${motivoRepostInvalido(repost) ?? 'ok'}');

  // Empty content is also fine for kind 6.
  final sinJson = Evento.crear(
    lector,
    kind: 6,
    content: '',
    tags: [
      ['e', nota.id, 'wss://relay.example.com'],
      ['p', nota.pubkey],
    ],
  );
  print('repost without JSON: ${motivoRepostInvalido(sinJson) ?? 'ok'}');

  // A quote repost: a normal note with a `q` tag pointing at
  // the quoted event, its relay hint and its author.
  final cita = Evento.crear(
    lector,
    kind: 1,
    content: 'esto, tal cual',
    tags: [
      ['q', nota.id, 'wss://relay.example.com', nota.pubkey],
    ],
  );
  print('quote: ${motivoRepostInvalido(cita) ?? 'ok'}');

  // Broken shapes the relay rejects without storing: no `e`
  // tag, embedded JSON of a different event than declared,
  // and a kind 16 trying to repost a kind 1 note.
  final sinE = Evento.crear(
    lector,
    kind: 6,
    content: '',
    tags: [
      ['p', nota.pubkey],
    ],
  );
  print('no e tag: ${motivoRepostInvalido(sinE)}');

  final otra = Evento.crear(autora, kind: 1, content: 'otra nota');
  final trucho = Evento.crear(
    lector,
    kind: 6,
    content: jsonEncode(otra.aJson()),
    tags: [
      ['e', nota.id, 'wss://relay.example.com'],
      ['p', nota.pubkey],
    ],
  );
  print('embedded mismatch: ${motivoRepostInvalido(trucho)}');

  final generico = Evento.crear(
    lector,
    kind: 16,
    content: '',
    tags: [
      ['e', nota.id, 'wss://relay.example.com'],
      ['p', nota.pubkey],
      ['k', '1'],
    ],
  );
  print('kind 16 of kind 1: ${motivoRepostInvalido(generico)}');
}
