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
// invalidArticleReason (the same validation ndart runs),
// and shows a broken article (no "d" tag) being rejected.
//
// Run it from the package root:
//
//   dart run example/nip23/kind30023.dart

import 'dart:convert';

import 'package:ndart/article.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';

void main() {
  final claves = ClavesNostr.generar();
  final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final articulo = Event.create(
    claves,
    kind: kindArticle,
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

  print('event valid: ${articulo.validate() == null}');
  print('article valid: ${invalidArticleReason(articulo) == null}');

  final sinD = Event.create(
    claves,
    kind: kindArticle,
    content: '# No identity\n\nThis one cannot be edited.',
    tags: [
      ['title', 'No identity'],
    ],
  );
  print('without d rejected: ${invalidArticleReason(sinD)}');

  print(const JsonEncoder.withIndent('  ').convert(articulo.toJson()));
}
