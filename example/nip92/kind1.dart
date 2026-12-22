// NIP-92, kind 1: media attachment metadata (`imeta`).
//
// An `imeta` tag describes one file linked from the
// note. Each entry after the tag name is a
// space-separated key/value pair, and the tag MUST
// carry `url` plus at least one more field. The other
// fields reuse the NIP-94 file-metadata shapes: `m`
// (MIME type), `x` (SHA-256 of the file), `dim`
// (width x height), `alt` (free text), `fallback`
// (an alternative copy), and so on. Unknown fields
// pass through, so other NIPs can extend the tag.
//
// This example signs a note with a valid `imeta`,
// checks it with the same validation the relay runs,
// and shows two tags the relay would reject: one with
// `url` alone, and two tags for the same URL. The
// relay never downloads the file or verifies its hash.
//
// Run it from the package root:
//
//   dart run example/nip92/kind1.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/imeta.dart';

void main() {
  final ana = NostrKeys.generate();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  const url = 'https://example.com/puerto.jpg';

  // A complete tag: url plus MIME type, hash, size,
  // dimensions, alt text and a fallback copy.
  final note = Event.create(
    ana,
    kind: 1,
    content: 'el puerto al amanecer $url',
    createdAt: now,
    tags: [
      [
        'imeta',
        'url $url',
        'm image/jpeg',
        'x ${'1' * 64}',
        'size 184320',
        'dim 1920x1080',
        'alt boats in the harbour at dawn',
        'fallback https://example.org/puerto.jpg',
      ],
    ],
  );
  print('note valid: ${invalidImetaReason(note) == null}');

  // `url` alone says nothing a client can use, so the
  // relay rejects it instead of storing it.
  final bare = Event.create(
    ana,
    kind: 1,
    content: url,
    createdAt: now + 10,
    tags: [
      ['imeta', 'url $url'],
    ],
  );
  print('url only: ${invalidImetaReason(bare)}');

  // One `imeta` per URL: two tags for the same file
  // could disagree, with no way to tell which wins.
  final doubled = Event.create(
    ana,
    kind: 1,
    content: url,
    createdAt: now + 20,
    tags: [
      ['imeta', 'url $url', 'm image/jpeg'],
      ['imeta', 'url $url', 'm image/png'],
    ],
  );
  print('two tags, one url: ${invalidImetaReason(doubled)}');
}
