// NIP-73, kind 1: a note about external content.
//
// An `i` tag references an object outside Nostr (a book,
// a web page, a podcast, a place…) and a `k` tag declares
// its type, so clients can query the relay by exact `#i`
// or by type `#k`. Every `i` needs its matching `k`, and
// the identifier must be in the normalized form from the
// spec table. In NIP-22 comments the root pair is the
// uppercase `I`/`K` with the same values.
//
// This example builds a note referencing a book by ISBN
// and a web page, plus a note whose `i` has no `k` and
// one whose `k` matches no `i`, both of which the relay
// rejects, checking each one with the same validation
// the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip73/kind1.dart

import 'package:ndart/keys.dart';
import 'package:ndart/external_content.dart';
import 'package:ndart/event.dart';

void main() {
  final me = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The type each identifier declares, which is what the
  // matching `k` tag must carry.
  print('isbn type: ${externalContentType('isbn:9780765382030')}');
  print('web type: ${externalContentType('https://example.com/book')}');

  // A note about a book and its web page: one `k` per type.
  final note = Event.create(
    me,
    kind: 1,
    content: 'Great book, worth reading.',
    createdAt: now,
    tags: [
      ['i', 'isbn:9780765382030'],
      ['k', 'isbn'],
      ['i', 'https://example.com/book'],
      ['k', 'web'],
    ],
  );
  print('note valid: ${invalidExternalContentReason(note) == null}');

  // An `i` without its `k` is not accepted.
  final missingK = Event.create(
    me,
    kind: 1,
    content: 'hi',
    createdAt: now + 1,
    tags: [
      ['i', 'isbn:9780765382030'],
    ],
  );
  print('missing k rejected: ${invalidExternalContentReason(missingK)}');

  // A `k` type with no matching `i` is not accepted either.
  final orphanK = Event.create(
    me,
    kind: 1,
    content: 'hi',
    createdAt: now + 2,
    tags: [
      ['i', 'isbn:9780765382030'],
      ['k', 'isbn'],
      ['k', 'web'],
    ],
  );
  print('orphan k rejected: ${invalidExternalContentReason(orphanK)}');
}
