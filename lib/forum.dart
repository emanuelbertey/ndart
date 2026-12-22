/// NIP-7D, relay side: forum threads, kind 11. A thread is
/// the root of a forum-style conversation: the text goes in
/// `content` and it should carry a `title` tag with the
/// title (the spec says SHOULD, not MUST: without a title it
/// still gets in, and the client shows the content). Replies
/// are neither kind 11 nor kind 1 notes with `e`: they are
/// NIP-22 comments, kind 1111, with root `E`/`K=11`/`P` and
/// parent `e`/`k`/`p`, always against the root so arbitrary
/// hierarchies do not nest; comment.dart already
/// validates that, and the thread is requested by `#E`.
///
/// What is validated here is the thread's shape: non-empty
/// content and, when a `title` is present, exactly one,
/// exactly `["title", "the title"]`, non-empty and a single
/// line (two titles, or one with line breaks, would be
/// ambiguous for the thread list). The `title` of other
/// kinds belongs to their owners (NIP-23 article, NIP-99
/// classified, and so on) and is not touched here. Unknown
/// tags and the common ones (`t` hashtag, `p` mention, `h`
/// group) pass: their own NIPs validate them where that
/// applies. Since `title` is not a single-letter tag, it is
/// not filtered by `#title` (NIP-01/12); threads are listed
/// by `kinds: [11]`.
library;

import 'event.dart';

String _invalid(String detail) => 'invalid: $detail (NIP-7D)';

/// Why [event] is not a well-formed kind 11 forum thread,
/// or null when it is not kind 11 at all or when it is well
/// formed: non-empty `content`, and at most one `title` tag
/// of exactly two elements, non-empty and a single line
/// with no control characters. The returned reason is ready
/// to send back in an `OK`/`CLOSED` message.
String? invalidForumReason(Event event) {
  if (event.kind != 11) return null;

  if (event.content.trim().isEmpty) {
    return _invalid('hilo kind 11 sin texto en content');
  }

  var seen = 0;
  for (final tag in event.tags) {
    if (tag.isEmpty || tag[0] != 'title') continue;
    seen++;
    if (seen > 1) {
      return _invalid('tag title duplicado en hilo kind 11');
    }
    if (tag.length != 2) {
      return _invalid(
        'tag title debe ser '
        '["title", <string>]',
      );
    }
    final title = tag[1];
    if (title.trim().isEmpty) {
      return _invalid('título vacío, omití el tag title');
    }
    for (final c in title.codeUnits) {
      if (c < 0x20 || c == 0x7f) {
        return _invalid(
          'título de una sola línea, sin '
          'saltos ni controles',
        );
      }
    }
  }
  return null;
}
