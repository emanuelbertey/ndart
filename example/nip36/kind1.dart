// NIP-36, kind 1: a note flagged with a content warning.
//
// Sensitive content carries the tag
// ["content-warning", <reason>?], with the reason optional.
// The tag may go on any kind; clients hide the content until
// the reader approves it, while the relay stores and serves
// the event as-is. Fine-grained labels use the NIP-32 "L"/"l"
// tags, which are the ones filters can match ("#L"/"#l").
//
// This example builds a flagged note (the shape from the
// spec) and a bare-tag note, checks both with
// invalidContentWarningReason (the validation ndart runs),
// then shows a duplicated tag and an empty reason rejected.
//
// Run it from the package root:
//
//   dart run example/nip36/kind1.dart

import 'package:ndart/content_warning.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';

void main() {
  final ana = NostrKeys.generate();

  final flagged = Event.create(
    ana,
    kind: 1,
    content: 'sensitive content #hashtag\n',
    tags: [
      ['t', 'hashtag'],
      ['L', 'content-warning'],
      ['l', 'reason', 'content-warning'],
      ['content-warning', 'spoilers ahead'],
    ],
  );
  print('flagged note id: ${flagged.id}');
  print(
    'flagged note valid: '
    '${invalidContentWarningReason(flagged) == null}',
  );

  // The bare tag is enough: the reason is optional.
  final bare = Event.create(
    ana,
    kind: 1,
    content: 'hidden until approved',
    tags: [
      ['content-warning'],
    ],
  );
  print(
    'bare tag valid: '
    '${invalidContentWarningReason(bare) == null}',
  );

  // Two warnings would leave the client guessing which
  // reason to show, so the relay rejects the event.
  final duplicated = Event.create(
    ana,
    kind: 1,
    content: 'broken warning',
    tags: [
      ['content-warning', 'one reason'],
      ['content-warning', 'another reason'],
    ],
  );
  print(
    'duplicated rejected: '
    '${invalidContentWarningReason(duplicated)}',
  );

  // An empty reason says nothing; omit it instead.
  final empty = Event.create(
    ana,
    kind: 1,
    content: 'broken warning',
    tags: [
      ['content-warning', ''],
    ],
  );
  print(
    'empty reason rejected: '
    '${invalidContentWarningReason(empty)}',
  );
}
