/// NIP-68 photo feeds, relay side: kind 20 is a regular
/// event where the photo is the center and lives outside
/// the event, referenced by NIP-92 `imeta` tags (whose
/// shape is already validated in lib/imeta.dart). Several
/// `imeta` tags mean several photos in one post; `content`
/// is the description and may be empty.
///
/// What is required here is what the spec mandates plus
/// the shape of the known optional parts: exactly one
/// non-empty `title`, at least one `imeta`, and each
/// `imeta` with an accepted image `m` (only
/// apng/avif/gif/jpeg/png/webp, the spec's closed list),
/// `annotate-user` inside the `imeta` as
/// `pubkey-hex64:posX:posY` with positions from 0 to 1,
/// and a `thumbhash` with no spaces. The loose `m`/`x`
/// tags the spec adds for filtering and querying by hash,
/// when present, must match the `m`/`x` fields of the
/// `imeta` tags: a loose `m`/`x` that belongs to no photo
/// in the post would make `#m`/`#x` filters lie. Tagged
/// `p`, `content-warning`, `location` and `g` (geohash)
/// are checked for shape; `t` is validated by NIP-24 and
/// the language `L`/`l` tags by NIP-32. Unknown tags
/// pass, and the relay neither downloads the photo nor
/// verifies its hash: that is the client's job.
library;

import 'event.dart';

const _pictureMimes = {
  'image/apng',
  'image/avif',
  'image/gif',
  'image/jpeg',
  'image/png',
  'image/webp',
};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _position = RegExp(r'^(0(\.[0-9]+)?|1(\.0+)?)$');

bool _isValidRelayUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Why [event] is not a well-formed kind 20 photo post, or
/// null when it is not kind 20 at all or when it is well
/// formed: exactly one non-empty `title`, at least one
/// `imeta` whose `m` is an accepted image type, well-formed
/// `annotate-user`/`thumbhash` fields, loose `m`/`x` tags
/// mirroring the `imeta` fields, and well-shaped `p`,
/// `content-warning`, `location` and `g` tags. This runs
/// after NIP-92, so each `imeta` entry is already a
/// `key value` pair with a `url` and known fields in shape.
/// The returned reason is ready to send back in an
/// `OK`/`CLOSED` message.
String? invalidPictureReason(Event event) {
  if (event.kind != 20) return null;
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-68)';

  final titles = tags('title');
  if (titles.length != 1 ||
      titles.single.length < 2 ||
      titles.single[1].trim().isEmpty) {
    return invalid('foto exige exactamente un tag title no vacío');
  }

  final imetas = tags('imeta');
  if (imetas.isEmpty) {
    return invalid('foto sin tag imeta con la imagen');
  }
  final mimes = <String>{};
  final hashes = <String>{};
  var allHaveHash = true;
  for (final imeta in imetas) {
    String? mime;
    String? hash;
    for (final entry in imeta.sublist(1)) {
      final split = entry.indexOf(' ');
      if (split <= 0) continue; // NIP-92 already rejected it
      final key = entry.substring(0, split);
      final value = entry.substring(split + 1);
      if (key == 'm') mime = value;
      if (key == 'x') hash = value;
      if (key == 'thumbhash' && value.contains(' ')) {
        return invalid('thumbhash de imeta sin espacios');
      }
      if (key == 'annotate-user') {
        final parts = value.split(':');
        if (parts.length != 3 ||
            !_hex64.hasMatch(parts[0]) ||
            !_position.hasMatch(parts[1]) ||
            !_position.hasMatch(parts[2])) {
          return invalid(
            'annotate-user de imeta debe ser '
            '"<pubkey hex64>:<posX 0..1>:<posY 0..1>"',
          );
        }
      }
    }
    if (mime == null) {
      return invalid('imeta de foto sin campo m');
    }
    if (!_pictureMimes.contains(mime)) {
      return invalid(
        'imeta de foto con m no aceptado: $mime '
        '(solo apng/avif/gif/jpeg/png/webp)',
      );
    }
    mimes.add(mime);
    if (hash == null) {
      allHaveHash = false;
    } else {
      hashes.add(hash);
    }
  }

  // Loose m/x tags for filtering: when present, an exact
  // mirror of the imeta fields, with no repeats.
  final looseM = <String>{};
  for (final tag in tags('m')) {
    if (tag.length != 2 || !_pictureMimes.contains(tag[1])) {
      return invalid(
        'tag m de foto debe ser un MIME de imagen '
        'aceptado (apng/avif/gif/jpeg/png/webp)',
      );
    }
    if (!looseM.add(tag[1])) {
      return invalid('tag m repetido en foto');
    }
  }
  if (looseM.isNotEmpty &&
      (looseM.length != mimes.length || !looseM.containsAll(mimes))) {
    return invalid(
      'tags m sueltos no coinciden con los m de '
      'los imeta de la foto',
    );
  }
  final looseX = <String>{};
  for (final tag in tags('x')) {
    if (tag.length != 2 || !_hex64.hasMatch(tag[1])) {
      return invalid('tag x de foto debe ser SHA-256 hex64');
    }
    if (!looseX.add(tag[1])) {
      return invalid('tag x repetido en foto');
    }
  }
  if (looseX.isNotEmpty &&
      (!allHaveHash ||
          looseX.length != hashes.length ||
          !looseX.containsAll(hashes))) {
    return invalid(
      'tags x sueltos no coinciden con los x de '
      'los imeta de la foto',
    );
  }

  final tagged = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
      return invalid(
        'etiquetado p de foto debe ser pubkey hex64 '
        'con relay hint opcional',
      );
    }
    if (!tagged.add(tag[1])) {
      return invalid('etiquetado p repetido en foto');
    }
    if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
      return invalid('relay hint de p en foto no es ws(s)');
    }
  }

  final warnings = tags('content-warning');
  if (warnings.length > 1 ||
      (warnings.isNotEmpty && warnings.single.length > 2)) {
    return invalid(
      'tag content-warning duplicado o con '
      'elementos de más en foto',
    );
  }

  final places = tags('location');
  if (places.length > 1 ||
      (places.isNotEmpty &&
          (places.single.length != 2 || places.single[1].trim().isEmpty))) {
    return invalid(
      'location de foto debe ser un solo tag con '
      'el lugar no vacío',
    );
  }

  final geohashes = <String>{};
  for (final tag in tags('g')) {
    if (tag.length != 2 || !_geohash.hasMatch(tag[1])) {
      return invalid('tag g de foto debe ser un geohash');
    }
    if (!geohashes.add(tag[1])) {
      return invalid('tag g repetido en foto');
    }
  }
  return null;
}
