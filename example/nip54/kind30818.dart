// NIP-54, kind 30818: a wiki article.
//
// The article is addressable: its identity is the normalized
// `d` tag (lowercase, spaces as `-`, punctuation dropped), so
// several authors can write about the same topic and the
// client picks which version to show. The `content` is Djot
// (wikilinks like [[Bitcoin]] belong to the client; the relay
// does not parse it), with optional `title` and `summary`
// tags. Merge requests are kind 818 and redirects kind
// 30819. This example builds a kind 30818 event and checks
// its shape with the same validation the relay runs on the
// way in.
//
// Run it from the package root:
//
//   dart run example/nip54/kind30818.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/wiki.dart';

void main() {
  final autor = NostrKeys.generate();

  // The topic name must be normalized before it goes in `d`.
  print('normalized d: ${normalizeDTagWiki("What's Up?")}');

  final articulo = Event.create(
    autor,
    kind: kindArticleWiki,
    content:
        'A wiki is a hypertext publication collaboratively '
        'edited by its audience. See also [[Bitcoin]].',
    tags: [
      ['d', 'wiki'],
      ['title', 'Wiki'],
      ['summary', 'Collaboratively edited hypertext'],
    ],
  );

  print('kind: ${articulo.kind}');
  // Null means well formed: normalized `d`, non-empty Djot
  // content, unique title/summary.
  print('rejection reason: ${invalidWikiReason(articulo)}');

  // An unnormalized `d` would split the topic in two.
  final sinNormalizar = Event.create(
    autor,
    kind: kindArticleWiki,
    content: 'About the wiki.',
    tags: [
      ['d', 'Wiki Article'],
    ],
  );
  print('unnormalized d: ${invalidWikiReason(sinNormalizar)}');
}
