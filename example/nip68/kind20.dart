// NIP-68, kind 20: a photo post.
//
// The photo itself lives outside the event: an `imeta` tag
// (NIP-92) points at it with `url`, its image type in `m`
// and its SHA-256 in `x`. A `title` tag is required and
// `content` is the description, which may be empty. The
// loose `m`/`x` tags repeat the imeta fields so clients
// can filter by `#m`/`#x`; when present they must mirror
// the imeta exactly. This example builds a photo post and
// checks its shape with the same validation the relay runs
// on the way in.
//
// Run it from the package root:
//
//   dart run example/nip68/kind20.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/picture.dart';

void main() {
  final autor = ClavesNostr.generar();
  final hash = 'a' * 64;

  final foto = Evento.crear(
    autor,
    kind: 20,
    content: 'The coast at dawn',
    tags: [
      ['title', 'Costa Rica'],
      [
        'imeta',
        'url https://example.com/coast.jpg',
        'm image/jpeg',
        'x $hash',
        'alt A scenic photo overlooking the coast',
      ],
      ['m', 'image/jpeg'],
      ['x', hash],
      ['t', 'coast'],
      ['location', 'Puntarenas, Costa Rica'],
      ['g', 'd1r0'],
    ],
  );

  print('kind: ${foto.kind}');
  print('title: ${foto.tags.first[1]}');
  // Null means well formed: title plus an image imeta.
  print('rejection reason: ${invalidPictureReason(foto)}');

  // A video is not a photo: only apng/avif/gif/jpeg/png/webp
  // are accepted in the imeta `m` field.
  final video = Evento.crear(
    autor,
    kind: 20,
    content: '',
    tags: [
      ['title', 'Clip'],
      ['imeta', 'url https://example.com/clip.mp4', 'm video/mp4'],
    ],
  );
  print('video instead of photo: ${invalidPictureReason(video)}');
}
