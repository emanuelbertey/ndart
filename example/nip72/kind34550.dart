// NIP-72, kind 34550: a moderated community definition,
// plus the kind 4550 approval of a post in it.
//
// The definition is addressable: its `d` tag is the
// community identity, `name`/`description`/`image`/
// `rules` describe it, moderators go in `p` tags marked
// `moderator`, and preferred relays in `relay` tags with
// an optional `author`/`requests`/`approvals` mark. A
// post is a NIP-22 comment (kind 1111) rooted at the
// community coordinate `34550:<pubkey>:<d>`, and a
// moderator approves it with kind 4550: community `a`,
// the post in `e`, its author in `p`, its kind in `k`,
// and the full post embedded as JSON in `content`
// (required when the approval uses an `e` tag). Anyone
// may publish an approval; clients decide which ones to
// honor, normally at least the moderators'.
//
// This example builds a definition, a post and its
// approval, plus an approval missing the embedded post
// that the relay rejects, checking each one with the
// same validation the relay runs.
//
// Run it from the package root:
//
//   dart run example/nip72/kind34550.dart

import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/community.dart';
import 'package:ndart/event.dart';

void main() {
  final owner = NostrKeys.generate();
  final moderator = NostrKeys.generate();
  final author = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The community definition, addressed by its
  // coordinate `34550:<owner pubkey>:dart`.
  final community = Event.create(
    owner,
    kind: 34550,
    content: '',
    createdAt: now,
    tags: [
      ['d', 'dart'],
      ['name', 'Dart'],
      ['description', 'Dart talk, moderated.'],
      ['image', 'https://example.com/dart.png', '256x256'],
      ['rules', 'Be kind.'],
      ['p', moderator.publicKey, 'wss://relay.example.com', 'moderator'],
      ['relay', 'wss://relay.example.com', 'author'],
      ['relay', 'wss://relay.example.com', 'approvals'],
    ],
  );
  print('definition valid: ${invalidCommunityReason(community) == null}');
  final coordinate = '34550:${owner.publicKey}:dart';

  // A top-level post: a NIP-22 comment rooted at the
  // community (uppercase root, lowercase parent).
  final post = Event.create(
    author,
    kind: 1111,
    content: 'Hello, community.',
    createdAt: now + 1,
    tags: [
      ['A', coordinate],
      ['K', '34550'],
      ['P', owner.publicKey],
      ['a', coordinate],
      ['k', '34550'],
      ['p', owner.publicKey],
    ],
  );

  // The moderator approves it, embedding the full post.
  final approval = Event.create(
    moderator,
    kind: 4550,
    content: jsonEncode(post.toJson()),
    createdAt: now + 2,
    tags: [
      ['a', coordinate],
      ['e', post.id],
      ['p', author.publicKey],
      ['k', '1111'],
    ],
  );
  print('approval valid: ${invalidCommunityReason(approval) == null}');

  // With an `e` tag the embedded post is required, so
  // the same approval with empty content is rejected.
  final bare = Event.create(
    moderator,
    kind: 4550,
    content: '',
    createdAt: now + 3,
    tags: [
      ['a', coordinate],
      ['e', post.id],
      ['p', author.publicKey],
      ['k', '1111'],
    ],
  );
  print(
    'approval without embedded post rejected: '
    '${invalidCommunityReason(bare)}',
  );
}
