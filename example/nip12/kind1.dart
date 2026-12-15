// NIP-12, kind 1: generic tag queries in a REQ filter.
//
// Any single-letter filter key such as "#t" matches against
// the second element of that letter's tags: OR between the
// values of one letter, AND across different letters. This
// example builds a kind 1 note with a "t" tag and checks it
// against two filters with Filtro.coincide, the same test
// the relay uses for live broadcast.
//
// Run it from the package root:
//
//   dart run example/nip12/kind1.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/filtro.dart';

void main() {
  final claves = ClavesNostr.generar();
  final nota = Evento.crear(
    claves,
    kind: 1,
    content: 'Hello from ndart!',
    tags: [
      ['t', 'ndart'],
      ['t', 'nostr'],
    ],
  );

  // "#t" accepts either topic, so the note matches.
  final porTema = Filtro({
    'kinds': [1],
    '#t': ['bitcoin', 'nostr'],
  });
  print('matches #t nostr: ${porTema.coincide(nota)}');

  // A different letter is ANDed in: no "e" tag, no match.
  final porTemaYRespuesta = Filtro({
    'kinds': [1],
    '#t': ['nostr'],
    '#e': ['0' * 64],
  });
  print('also needs #e: ${porTemaYRespuesta.coincide(nota)}');
}
