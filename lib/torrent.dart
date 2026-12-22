/// NIP-35 torrents, relay side: the kind 2003 index and the
/// kind 2004 comment. The relay hosts neither files nor the
/// `.torrent`: it stores the signed metadata a client uses to
/// build the magnet link and to search by `#x`, `#t` or `#i`.
///
/// Kind 2003 needs exactly one non-empty `title` and one `x`
/// tag with the v1 info hash (SHA-1, 40 lowercase hex chars),
/// at least one `file` tag with a clean relative path and a
/// canonical byte size (no repeated paths), optional unique
/// `tracker` URLs (udp/http/https), single-word `t`
/// categories (uppercase allowed, e.g. `HD`) and `i` external
/// catalog references (`tcat:`, `newznab:`, `imdb:tt...`,
/// `tmdb:`/`ttvdb:`/`mal:`/`anilist:`). The content is the
/// long description and may be empty.
///
/// Kind 2004 is a comment on a torrent: non-empty content and
/// at least one NIP-10 `e` tag, with exactly one `root`
/// marker (the torrent) and at most one `reply` when markers
/// are used; the old positional form is also accepted. The
/// referenced torrent need not be stored on this relay.
///
/// Unknown tags pass through (torrent-client extensions); a
/// malformed shape is rejected and not stored.
library;

import 'event.dart';

final _hex40 = RegExp(r'^[0-9a-f]{40}$');
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _category = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$');
final _tcatSegment = RegExp(r'^[a-z0-9][a-z0-9-]*$');
final _canonicalInt = RegExp(r'^(0|[1-9]\d*)$');

/// Catalog `i` prefixes with a numeric id and an optional
/// second level (media type) depending on the base.
const _catalogs = {
  'tmdb': {'movie', 'tv'},
  'ttvdb': {'movie', 'series'},
  'mal': {'anime', 'manga'},
  'anilist': {'anime', 'manga'},
};

/// NIP-10 relay hint: empty is fine (no hint); when present
/// it is a ws/wss URL with a host.
bool _validRelayHint(String value) {
  if (value.isEmpty) return true;
  if (value.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _validTracker(String value) {
  if (value.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      const {'udp', 'http', 'https'}.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.fragment.isEmpty &&
      !value.contains('#');
}

bool _validCatalogReference(String value) {
  final cut = value.indexOf(':');
  if (cut <= 0) return false;
  final prefix = value.substring(0, cut);
  final rest = value.substring(cut + 1);
  if (prefix == 'tcat') {
    // Category path: video,movie,4k (no empty parts).
    return rest.isNotEmpty &&
        rest.split(',').every((s) => _tcatSegment.hasMatch(s));
  }
  if (prefix == 'newznab') {
    return _canonicalInt.hasMatch(rest) && rest != '0';
  }
  if (prefix == 'imdb') {
    return RegExp(r'^tt\d{7,}$').hasMatch(rest);
  }
  final types = _catalogs[prefix];
  if (types == null) return false;
  final parts = rest.split(':');
  if (parts.length == 1) {
    return _canonicalInt.hasMatch(parts.single) && parts.single != '0';
  }
  return parts.length == 2 &&
      types.contains(parts[0]) &&
      _canonicalInt.hasMatch(parts[1]) &&
      parts[1] != '0';
}

/// Returns null when [event] is neither a torrent index
/// (kind 2003) nor a torrent comment (kind 2004), or when it
/// is well formed; otherwise returns the rejection reason,
/// an `invalid: ... (NIP-35)` message the relay can send
/// back to the publishing client.
String? invalidTorrentReason(Event event) {
  if (event.kind == 2003) return _torrentReason(event);
  if (event.kind == 2004) return _commentReason(event);
  return null;
}

String? _torrentReason(Event event) {
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-35)';

  final titles = tags('title');
  if (titles.length != 1 ||
      titles.single.length != 2 ||
      titles.single[1].trim().isEmpty) {
    return invalid(
      'torrent exige exactamente un tag title '
      'no vacío',
    );
  }

  final hashes = tags('x');
  if (hashes.length != 1 ||
      hashes.single.length != 2 ||
      !_hex40.hasMatch(hashes.single[1])) {
    return invalid(
      'torrent exige exactamente un tag x con '
      'el info hash v1 (40 hex minúscula)',
    );
  }

  final files = tags('file');
  if (files.isEmpty) {
    return invalid(
      'torrent sin tag file: el índice lista '
      'los archivos con su tamaño',
    );
  }
  final paths = <String>{};
  for (final file in files) {
    if (file.length != 3) {
      return invalid(
        'tag file debe ser ["file", <path>, '
        '<tamaño en bytes>]',
      );
    }
    final path = file[1];
    // Full path inside the torrent: relative, without
    // leaving the tree with .. or empty/filler segments.
    final segments = path.split('/');
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.contains('\\') ||
        segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      return invalid(
        'path de file "$path" no es un path '
        'relativo limpio dentro del torrent',
      );
    }
    if (!paths.add(path)) {
      return invalid('tag file repetido para "$path"');
    }
    final size = file[2];
    // Canonical decimal integer fitting a 64-bit int: a size
    // that does not parse leaves the client unable to add up
    // the torrent's weight.
    if (!_canonicalInt.hasMatch(size) || int.tryParse(size) == null) {
      return invalid(
        'tamaño de file "$path" debe ser bytes '
        'en entero decimal canónico',
      );
    }
  }

  final trackers = <String>{};
  for (final tracker in tags('tracker')) {
    if (tracker.length != 2 || !_validTracker(tracker[1])) {
      return invalid(
        'tag tracker debe ser URL udp/http/https '
        'con host',
      );
    }
    if (!trackers.add(tracker[1])) {
      return invalid('tag tracker repetido: ${tracker[1]}');
    }
  }

  final categories = <String>{};
  for (final category in tags('t')) {
    if (category.length != 2 || !_category.hasMatch(category[1])) {
      return invalid(
        'tag t de categoría debe ser una palabra '
        '(movie, tv, HD, 4k), sin espacios',
      );
    }
    if (!categories.add(category[1])) {
      return invalid('tag t repetido: ${category[1]}');
    }
  }

  final references = <String>{};
  for (final reference in tags('i')) {
    if (reference.length != 2 || !_validCatalogReference(reference[1])) {
      return invalid(
        'tag i "${reference.length > 1 ? reference[1] : ''}" '
        'no es referencia de catálogo NIP-35 (tcat:/newznab:/'
        'imdb:tt…/tmdb:/ttvdb:/mal:/anilist:)',
      );
    }
    if (!references.add(reference[1])) {
      return invalid('tag i repetido: ${reference[1]}');
    }
  }
  return null;
}

String? _commentReason(Event event) {
  String invalid(String detail) => 'invalid: $detail (NIP-35)';

  if (event.content.trim().isEmpty) {
    return invalid(
      'comentario de torrent kind 2004 sin '
      'contenido',
    );
  }
  var roots = 0;
  var replies = 0;
  var references = 0;
  for (final t in event.tags) {
    if (t.isEmpty) continue;
    if (t[0] == 'e') {
      references++;
      // NIP-10 shape: ["e", id, relay?, marker?, pubkey?].
      if (t.length < 2 || t.length > 5 || !_hex64.hasMatch(t[1])) {
        return invalid(
          'tag e de comentario debe ser '
          '["e", <id hex64>, <relay?>, <marcador?>, <pubkey?>]',
        );
      }
      if (t.length >= 3 && !_validRelayHint(t[2])) {
        return invalid(
          'hint de relay del tag e debe ser '
          'URL ws/wss',
        );
      }
      if (t.length >= 4 && t[3].isNotEmpty) {
        if (t[3] == 'root') {
          roots++;
        } else if (t[3] == 'reply') {
          replies++;
        } else if (t[3] != 'mention') {
          return invalid(
            'marcador del tag e debe ser '
            'root/reply/mention (NIP-10)',
          );
        }
      }
      if (t.length >= 5 && t[4].isNotEmpty && !_hex64.hasMatch(t[4])) {
        return invalid('pubkey del tag e debe ser hex64');
      }
    }
    if (t[0] == 'p') {
      if (t.length < 2 || t.length > 3 || !_hex64.hasMatch(t[1])) {
        return invalid(
          'tag p de comentario debe ser '
          '["p", <pubkey hex64>, <relay?>]',
        );
      }
      if (t.length == 3 && !_validRelayHint(t[2])) {
        return invalid(
          'hint de relay del tag p debe ser '
          'URL ws/wss',
        );
      }
    }
  }
  if (references == 0) {
    return invalid(
      'comentario kind 2004 sin tag e al torrent '
      'comentado',
    );
  }
  // With markers, the thread has a single root (the torrent)
  // and at most one reply (the parent); without markers it is
  // the old positional form and nothing more is required.
  if ((roots > 0 || replies > 0) && roots != 1) {
    return invalid(
      'comentario con marcadores NIP-10 exige '
      'exactamente un e root (el torrent)',
    );
  }
  if (replies > 1) {
    return invalid('comentario con más de un e reply');
  }
  return null;
}
