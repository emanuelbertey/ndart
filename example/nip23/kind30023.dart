// NIP-23, kind 30023: long-form article.
//
// A kind 30023 event is an addressable Markdown article: its
// "d" tag is the editable identity, so publishing a newer
// event with the same author, kind and "d" replaces the old
// version. Optional metadata tags are "title", "summary",
// "image" (an http(s) URL) and "published_at" (unix seconds
// of first publication); "t" tags carry the topics.
//
// This example signs a kind 30023 article, checks it with
// motivoArticuloInvalido (the same validation ndart runs),
// and shows a broken article (no "d" tag) being rejected.
//
// Run it from the package root:
//
//   dart run example/nip23/kind30023.dart

import 'dart:convert';

import 'package:ndart/articulo.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  final claves = ClavesNostr.generar();
  final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final articulo = Evento.crear(
    claves,
    kind: kindArticulo,
    content: '# Mate\n\nA short guide to mate.',
    tags: [
      ['d', 'mate-guide'],
      ['title', 'A short guide to mate'],
      ['summary', 'How to prepare mate, briefly.'],
      ['image', 'https://ejemplo.com/mate.jpg'],
      ['published_at', '$ahora'],
      ['t', 'mate'],
      ['t', 'uruguay'],
    ],
  );

  print('event valid: ${articulo.validar() == null}');
  print('article valid: ${motivoArticuloInvalido(articulo) == null}');

  final sinD = Evento.crear(
    claves,
    kind: kindArticulo,
    content: '# No identity\n\nThis one cannot be edited.',
    tags: [
      ['title', 'No identity'],
    ],
  );
  print('without d rejected: ${motivoArticuloInvalido(sinD)}');

  print(const JsonEncoder.withIndent('  ').convert(articulo.aJson()));
}
