// NIP-71, kind 21: a normal video event.
//
// The video itself lives outside the event: each `imeta`
// tag (NIP-92) is one variant, pointing at the file with
// `url` and its media type in `m` (`video/*`, HLS, or an
// `audio/*` track). A single non-empty `title` is required,
// at least one variant must be video, and `content` is the
// summary, which may be empty. Kind 22 is the short form;
// 34235/34236 are the addressable (editable) versions and
// also require a `d` tag. This example builds a kind 21
// event and checks its shape with the same validation the
// relay runs on the way in.
//
// Run it from the package root:
//
//   dart run example/nip71/kind21.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/video.dart';

void main() {
  final autor = ClavesNostr.generar();
  final hash = 'a' * 64;

  final video = Evento.crear(
    autor,
    kind: 21,
    content: 'The harbor at sunset',
    tags: [
      ['title', 'Harbor at sunset'],
      ['duration', '29.223'],
      [
        'imeta',
        'url https://example.com/harbor-1080.mp4',
        'm video/mp4',
        'x $hash',
        'dim 1920x1080',
        'duration 29.223',
      ],
      [
        'imeta',
        'url https://example.com/harbor.m3u8',
        'm application/x-mpegurl',
        'x ${'b' * 64}',
      ],
      ['t', 'harbor'],
    ],
  );

  print('kind: ${video.kind}');
  print('title: ${video.tags.first[1]}');
  // Null means well formed: title plus a video variant.
  print('rejection reason: ${motivoVideoInvalido(video)}');

  // Audio alone is not a video: at least one imeta variant
  // must be video or HLS.
  final soloAudio = Evento.crear(
    autor,
    kind: 21,
    content: '',
    tags: [
      ['title', 'Harbor sounds'],
      ['imeta', 'url https://example.com/harbor.mp3', 'm audio/mp3'],
    ],
  );
  print('audio only: ${motivoVideoInvalido(soloAudio)}');
}
