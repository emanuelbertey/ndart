// NIP-50, kind 1: searching notes by content.
//
// NIP-50 adds a `search` field to the subscription filter:
// free text where every term must appear in the event
// content, case-insensitively. `key:value` extensions such
// as `include:spam` are not supported by this relay and are
// ignored, as the NIP requires for unknown extensions. A
// client asks for matching notes with a filter like:
//
//   ["REQ", "s1", {"kinds": [1], "search": "mate amargo"}]
//
// This example shows the three helpers behind that field on
// a kind 1 note: parsing the terms, checking a content
// against a search, and building the escaped SQL LIKE
// pattern used to find a term literally.
//
// Run it from the package root:
//
//   dart run example/nip50/kind1.dart

import 'package:ndart/busqueda.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  final claves = ClavesNostr.generar();
  final nota = Evento.crear(
    claves,
    kind: 1,
    content: 'El mate amargo, 100% casero',
  );

  // Terms are lowercased, deduplicated and stripped of
  // `key:value` extensions.
  print('terms: ${terminosBusqueda('Mate mate AMARGO include:spam')}');

  // Every term must appear in the content, ignoring case.
  print('matches "mate amargo": '
      '${contenidoCoincideBusqueda(nota.content, 'mate amargo')}');
  print('matches "mate dulce": '
      '${contenidoCoincideBusqueda(nota.content, 'mate dulce')}');
  // No useful terms matches anything.
  print('matches empty search: '
      '${contenidoCoincideBusqueda(nota.content, null)}');

  // The LIKE pattern escapes `%`, `_` and `\` so a term like
  // `100%` is searched literally, not as a wildcard.
  print('LIKE pattern for "100%": ${patronLike('100%')}');
}
