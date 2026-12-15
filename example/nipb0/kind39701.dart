// NIP-B0, kind 39701: the web bookmark.
//
// A kind 39701 event bookmarks a URI: it is addressable,
// so a newer bookmark from the same author with the same
// `d` replaces the older one. The `d` tag holds the
// bookmarked URI; for https it drops the scheme and
// starts at the hostname (`example.com/post`, not
// `https://example.com/post`), while other schemes keep
// the full URI. `content` is the description, `t` tags
// are topics, `title` is the link title and
// `published_at` the first publication time.
//
// This example builds a valid bookmark and two rejected
// ones, checking each with the same validation the
// relay runs.
//
// Run it from the package root:
//
//   dart run example/nipb0/kind39701.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/marcador_web.dart';

void main() {
  final author = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // An https bookmark: `d` starts at the hostname.
  final bookmark = Evento.crear(author,
      kind: 39701,
      content: 'A post worth keeping.',
      createdAt: now,
      tags: [
        ['d', 'example.com/post'],
        ['title', 'Example post'],
        ['t', 'nostr'],
        ['published_at', '$now'],
      ]);
  print('bookmark valid: ${motivoMarcadorWebInvalido(bookmark) == null}');

  // The https scheme must not appear in `d`, so clients
  // can ask for the bookmark with one canonical `#d`.
  final withScheme = Evento.crear(author,
      kind: 39701,
      content: '',
      createdAt: now + 1,
      tags: [
        ['d', 'https://example.com/post'],
      ]);
  print('https scheme rejected: ${motivoMarcadorWebInvalido(withScheme)}');

  // Topic tags must not repeat.
  final repeatedTopic = Evento.crear(author,
      kind: 39701,
      content: '',
      createdAt: now + 2,
      tags: [
        ['d', 'example.com/other'],
        ['t', 'nostr'],
        ['t', 'nostr'],
      ]);
  print('repeated t rejected: ${motivoMarcadorWebInvalido(repeatedTopic)}');
}
