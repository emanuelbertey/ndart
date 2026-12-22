// NIP-58, kind 30009: badge definition.
//
// The issuer publishes an addressable definition: a
// unique `d` (here "bravery"), plus optional `name`,
// `description`, `image` and `thumb` tags. Image and
// thumb values are http(s) URLs with optional
// `widthxheight` dimensions. Because the kind is
// addressable, republishing with the same `d`
// replaces the earlier definition. Awards (kind 8)
// then point at the coordinate
// `30009:issuer-pubkey:bravery`, and only that issuer
// may sign them.
//
// This example signs a valid definition, checks it
// with the same validation the relay runs, and shows
// two definitions the relay would reject: an image
// that is not a URL, and a duplicated `name`.
//
// Run it from the package root:
//
//   dart run example/nip58/kind30009.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/badge.dart';

void main() {
  final ana = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A complete definition, with image and thumbnail.
  final definition = Event.create(
    ana,
    kind: 30009,
    content: '',
    createdAt: now,
    tags: [
      ['d', 'bravery'],
      ['name', 'Medal of Bravery'],
      ['description', 'Awarded to users demonstrating bravery'],
      ['image', 'https://example.com/bravery.png', '1024x1024'],
      ['thumb', 'https://example.com/bravery_256.png', '256x256'],
    ],
  );
  print('definition valid: ${invalidBadgeReason(definition) == null}');
  print('award coordinate: 30009:${ana.publicKey}:bravery');

  // The image must be an http(s) URL clients can load,
  // not a bare file name.
  final bareImage = Event.create(
    ana,
    kind: 30009,
    content: '',
    createdAt: now + 10,
    tags: [
      ['d', 'bravery'],
      ['image', 'bravery.png'],
    ],
  );
  print('image not a url: ${invalidBadgeReason(bareImage)}');

  // One `name` only: two could disagree, with no way
  // to tell which one a client should show.
  final twoNames = Event.create(
    ana,
    kind: 30009,
    content: '',
    createdAt: now + 20,
    tags: [
      ['d', 'bravery'],
      ['name', 'Medal of Bravery'],
      ['name', 'Medalla de Valentía'],
    ],
  );
  print('two names: ${invalidBadgeReason(twoNames)}');
}
