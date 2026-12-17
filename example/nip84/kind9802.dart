// NIP-84, kind 9802: highlights.
//
// A highlight quotes a portion of something else: the
// highlighted text goes in `content`, the source is tagged
// with `a`/`e` (a Nostr event), `i` (a NIP-73 external
// identifier) or `r` (a URL or free text), and the source's
// author is credited with a `p` tag whose final element is
// the `author` or `editor` role. An optional `context` tag
// carries the surrounding text. With a `comment` tag it is
// a quote highlight: the highlighter adds their own words,
// and then every `p` needs a role and every `r` a mark, so
// mentions in the comment (`mention`) are told apart from
// the source and its attribution (`source`, `author`).
//
// This example builds a highlight of an article, a quote
// highlight of a web page, and one whose comment cites no
// source, and checks all three with the same validation
// the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip84/kind9802.dart

import 'package:ndart/keys.dart';
import 'package:ndart/highlight.dart';
import 'package:ndart/event.dart';

void main() {
  final author = NostrKeys.generate();
  final reader = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The article being highlighted (NIP-23, kind 30023).
  final article = Event.create(author,
      kind: 30023,
      content: '# Relay\n\nA relay stores signed events and '
          'serves them to whoever asks by filter.',
      createdAt: now,
      tags: [
        ['d', 'relay'],
        ['title', 'Relay'],
      ]);

  // The highlighted portion is the content; `a` and `e`
  // point at the source, `p` credits its author and
  // `context` keeps the surrounding sentence.
  final highlight = Event.create(reader,
      kind: kindHighlight,
      content: 'stores signed events',
      createdAt: now + 10,
      tags: [
        ['a', '30023:${author.publicKey}:relay', 'wss://relay.example.com'],
        ['e', article.id, 'wss://relay.example.com', author.publicKey],
        ['p', author.publicKey, 'wss://relay.example.com', 'author'],
        [
          'context',
          'A relay stores signed events and serves them to '
              'whoever asks by filter.'
        ],
      ]);
  print('highlight valid: ${invalidHighlightReason(highlight) == null}');

  // Quote highlight of a web page: the source `r` is marked
  // `source`, while the URL and the person mentioned in the
  // comment are marked `mention`.
  final quote = Event.create(reader,
      kind: kindHighlight,
      content: 'serves them to whoever asks by filter',
      createdAt: now + 20,
      tags: [
        ['r', 'https://example.com/relay', 'source'],
        ['r', 'https://example.com/filters', 'mention'],
        ['p', author.publicKey, '', 'mention'],
        ['comment', 'this is the part worth reading'],
      ]);
  print('quote highlight valid: ${invalidHighlightReason(quote) == null}');

  // A comment with no source cites nothing: the relay
  // rejects it, because nothing identifies what was
  // highlighted.
  final sourceless = Event.create(reader,
      kind: kindHighlight,
      content: 'great line',
      createdAt: now + 30,
      tags: [
        ['comment', 'loved this'],
      ]);
  print('comment without source: ${invalidHighlightReason(sourceless)}');
}
