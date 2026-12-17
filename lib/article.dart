/// NIP-23 long-form articles, relay side: kind 30023 is an
/// addressable Markdown article whose `d` tag is its editable
/// identity, with optional `title`/`summary`/`image`/
/// `published_at` metadata and `t` topic tags. Kind 30024 is
/// the deprecated draft (same shape, content encrypted by the
/// client; NIP-37 is the preferred path today). Replacement by
/// author+kind+`d` and the `#d`/`#t` filters are already
/// handled by NIP-01/SQLite; this file only validates the
/// NIP-23 shape.
library;

import 'event.dart';

/// NIP-23 long-form article kind (addressable, Markdown).
const kindArticle = 30023;

/// NIP-23 deprecated draft kind (same shape as [kindArticle],
/// content encrypted by the client).
const kindDraftArticle = 30024;

/// Returns null when [event] is not an article/draft or is
/// well formed; otherwise the rejection reason. A well-formed
/// article has non-empty content, exactly one non-empty `d`
/// tag, at most one non-empty `title`, `summary`, `image`
/// (an http(s) URL) and `published_at` (unix seconds) tag,
/// and no empty `t` topic tags.
String? invalidArticleReason(Event event) {
  if (event.kind != kindArticle && event.kind != kindDraftArticle) {
    return null;
  }
  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
      ];

  if (event.content.trim().isEmpty) {
    return 'invalid: artículo NIP-23 sin contenido';
  }
  // NIP-23 editability lives in the `d` tag: without it, every
  // version would be a different article and nothing would be
  // replaced.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
    return 'invalid: artículo NIP-23 exige exactamente un tag d '
        'no vacío';
  }
  for (final name in ['title', 'summary', 'image', 'published_at']) {
    final found = tags(name);
    if (found.length > 1) {
      return 'invalid: tag $name duplicado en artículo NIP-23';
    }
    if (found.isEmpty) continue;
    final tag = found.single;
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return 'invalid: tag $name vacío en artículo NIP-23';
    }
    if (name == 'image' &&
        !(tag[1].startsWith('https://') || tag[1].startsWith('http://'))) {
      return 'invalid: tag image de artículo NIP-23 no es URL http(s)';
    }
    if (name == 'published_at' && !RegExp(r'^\d+$').hasMatch(tag[1])) {
      return 'invalid: published_at de artículo NIP-23 no es '
          'timestamp unix en segundos';
    }
  }
  for (final tag in tags('t')) {
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return 'invalid: tag t vacío en artículo NIP-23';
    }
  }
  return null;
}
