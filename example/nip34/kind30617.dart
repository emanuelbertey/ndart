// NIP-34, kind 30617: repository announcement.
//
// A kind 30617 event announces a git repository on Nostr. It
// is addressable: author plus the `d` tag identify it, so
// publishing a newer announcement with the same `d` replaces
// the old one. The content stays empty; everything lives in
// tags:
//
//   d            repository id (unique per author)
//   name         display name
//   description  short description
//   web          web page(s) for browsing the repository
//   clone        git clone URL(s)
//   relays       relay(s) where patches/issues are expected
//   maintainers  pubkey(s) allowed to merge and set status
//   r            earliest unique commit, marked `euc`
//   t            free labels (not lowercase hashtags here)
//
// Other NIP-34 events (patches 1617, pull requests 1618,
// issues 1621) point back to this announcement with an `a`
// tag holding its `30617:pubkey:repo-id` coordinate.
//
// This example builds a real announcement and checks its
// shape with invalidGitReason, the same validation the relay
// runs before storing it.
//
// Run it from the package root:
//
//   dart run example/nip34/kind30617.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/git.dart';

void main() {
  final ana = NostrKeys.generate(); // repository owner
  final beto = NostrKeys.generate(); // maintainer
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final announcement = Event.create(
    ana,
    kind: 30617,
    content: '',
    createdAt: now,
    tags: [
      ['d', 'my-repo'],
      ['name', 'My Repo'],
      ['description', 'A small example repository'],
      ['web', 'https://example.com/my-repo'],
      ['clone', 'https://example.com/my-repo.git'],
      ['relays', 'wss://relay.example.com'],
      ['maintainers', beto.publicKey],
      // Earliest unique commit: a git commit id (hex40 for
      // SHA-1), marked `euc`.
      ['r', 'a' * 40, 'euc'],
      ['t', 'example'],
    ],
  );

  print(
    'kind: ${announcement.kind}, git kind: '
    '${isKindGit(announcement.kind)}',
  );
  print('git kinds: ${kindsGit.toList()..sort()}');
  print(
    'coordinate other events reference: '
    '30617:${ana.publicKey}:my-repo',
  );
  print(
    'relay shape check: '
    '${invalidGitReason(announcement) ?? 'valid'}',
  );

  // The same announcement without the `d` tag is rejected:
  // without it the repository has no stable identity.
  final noId = Event.create(
    ana,
    kind: 30617,
    content: '',
    createdAt: now,
    tags: [
      ['name', 'My Repo'],
    ],
  );
  print('without d tag: ${invalidGitReason(noId)}');
}
