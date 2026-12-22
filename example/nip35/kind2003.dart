// NIP-35, kind 2003: torrent index.
//
// A kind 2003 event announces a torrent without hosting any
// file: one `title`, one `x` with the v1 info hash (40
// lowercase hex chars, as it goes in the magnet link), at
// least one `file` with its path and size in bytes, and
// optional `tracker`, `t` category and `i` catalog tags.
// The content is the long description.
//
// Run it from the package root:
//
//   dart run example/nip35/kind2003.dart

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/torrent.dart';

void main() {
  final keys = NostrKeys.generate();
  const infoHash = '0123456789abcdef0123456789abcdef01234567';
  final torrent = Event.create(
    keys,
    kind: 2003,
    content: 'A public-domain film, restored edition.',
    tags: const [
      ['title', 'Example Film (2026)'],
      ['x', infoHash],
      ['file', 'Example Film/film.mkv', '734003200'],
      ['tracker', 'udp://tracker.example.com:6969/announce'],
      ['t', 'movie'],
      ['t', 'HD'],
      ['i', 'imdb:tt1234567'],
    ],
  );
  print(
    'torrent kind: ${torrent.kind}, '
    'valid: ${torrent.validate() == null}',
  );

  // The relay-side shape check: null means well formed.
  print('rejection reason: ${invalidTorrentReason(torrent)}');
  print('magnet: magnet:?xt=urn:btih:$infoHash');
}
