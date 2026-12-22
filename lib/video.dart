/// NIP-71 video events, relay side: kinds 21 (normal) and
/// 22 (short) are regular, while 34235/34236 are addressable
/// with a `d` tag (editable: replaced by author+kind+`d`, and
/// `#d`/`#t`/`#p` filters already resolve through
/// NIP-01/SQLite). The content is a summary/description and
/// may be empty; the video itself lives in the NIP-92
/// `imeta` tags (shape already validated in lib/imeta.dart,
/// including the `duration`/`bitrate`/`waveform` fields this
/// NIP defines).
///
/// This checks what the spec marks as required plus the
/// shape of the known optional tags: a single non-empty
/// `title`, a single non-empty `d` on addressable kinds, at
/// least one `imeta` and at least one video variant (each
/// `imeta` carries `m`: `video/*`, HLS
/// `application/x-mpegurl`, or an `audio/*` track;
/// `waveform` only on audio, and a well-formed track `l`
/// with language/standard/`ov`), numeric
/// `published_at`/`duration`, well-formed
/// `text-track`/`segment`/`p`/`origin`, and single
/// `alt`/`content-warning` tags. `t`/`r` are validated by
/// NIP-24.
///
/// Orientation and length are not enforced per kind: the
/// spec says nothing stops a long or horizontal short, that
/// is a client style distinction. Unknown tags pass through
/// (another NIP may add its own) and the relay never
/// downloads the video nor verifies hashes; that is the
/// client's job.
library;

import 'event.dart';

/// NIP-71 video kinds: 21 normal, 22 short, 34235/34236
/// addressable.
const kindsVideo = {21, 22, 34235, 34236};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _digits = RegExp(r'^[0-9]+$');
final _duration = RegExp(r'^[0-9]+(\.[0-9]+)?$');
final _language = RegExp(r'^[a-z]{2,3}(-[A-Za-z0-9]+)*$');
final _segment = RegExp(r'^([0-9]{2,}):([0-5][0-9]):([0-5][0-9])\.([0-9]{3})$');

bool _isValidWebUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

bool _isValidRelayUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Milliseconds of an `HH:MM:SS.sss` timestamp, or null.
int? _segmentMillis(String value) {
  final m = _segment.firstMatch(value);
  if (m == null) return null;
  return ((int.parse(m[1]!) * 60 + int.parse(m[2]!)) * 60 + int.parse(m[3]!)) *
          1000 +
      int.parse(m[4]!);
}

/// Returns null when the event is not a video or is well
/// formed; otherwise the rejection reason. Runs after
/// NIP-92: each `imeta` is already "key value" entries with
/// a `url` and known fields in their proper shape.
String? invalidVideoReason(Event event) {
  if (!kindsVideo.contains(event.kind)) return null;
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-71)';

  final addressable = event.kind >= 30000;
  final ds = tags('d');
  if (addressable &&
      (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty)) {
    return invalid(
      'video direccionable kind ${event.kind} exige exactamente '
      'un tag d no vacío',
    );
  }
  if (!addressable && ds.length > 1) {
    return invalid('tag d duplicado en video kind ${event.kind}');
  }

  final titles = tags('title');
  if (titles.length != 1 ||
      titles.single.length < 2 ||
      titles.single[1].trim().isEmpty) {
    return invalid('video exige exactamente un tag title no vacío');
  }

  // Variants: at least one imeta, each with an m of video,
  // HLS or an audio track, and at least one video variant.
  final imetas = tags('imeta');
  if (imetas.isEmpty) {
    return invalid('video sin tag imeta con la variante');
  }
  var hasVideo = false;
  for (final imeta in imetas) {
    final fields = <String, String>{};
    for (final entry in imeta.sublist(1)) {
      final cut = entry.indexOf(' ');
      if (cut > 0) {
        fields[entry.substring(0, cut)] = entry.substring(cut + 1);
      }
    }
    final mime = fields['m'];
    if (mime == null) {
      return invalid('imeta de video sin campo m');
    }
    final isVideo =
        mime.startsWith('video/') ||
        mime == 'application/x-mpegurl' ||
        mime == 'application/x-mpegURL' ||
        mime == 'application/vnd.apple.mpegurl';
    final isAudio = mime.startsWith('audio/');
    if (!isVideo && !isAudio) {
      return invalid(
        'imeta de video con m que no es video, HLS ni audio: $mime',
      );
    }
    if (isVideo) hasVideo = true;
    if (fields.containsKey('waveform') && !isAudio) {
      return invalid('waveform de imeta solo va en pista de audio');
    }
    final track = fields['l'];
    if (track != null) {
      final parts = track.split(' ');
      final rest = parts.sublist(1);
      if (!_language.hasMatch(parts.first) ||
          rest.any(
            (p) => !const {
              'ISO-639-1',
              'ISO-639-2',
              'ISO-639-3',
              'ov',
            }.contains(p),
          ) ||
          rest.toSet().length != rest.length ||
          (rest.contains('ov') && rest.last != 'ov')) {
        return invalid('campo l de imeta debe ser "<idioma> [ISO-639-1] [ov]"');
      }
    }
  }
  if (!hasVideo) {
    return invalid('video sin variante de video, solo audio');
  }

  for (final name in ['published_at', 'duration', 'alt']) {
    final found = tags(name);
    if (found.length > 1) {
      return invalid('tag $name duplicado en video');
    }
    if (found.isEmpty) continue;
    final tag = found.single;
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return invalid('tag $name vacío en video');
    }
    if (name == 'published_at' && !_digits.hasMatch(tag[1])) {
      return invalid('published_at de video no es timestamp unix en segundos');
    }
    if (name == 'duration' && !_duration.hasMatch(tag[1])) {
      return invalid('duration de video no es segundos no negativos');
    }
  }

  final warnings = tags('content-warning');
  if (warnings.length > 1) {
    return invalid('tag content-warning duplicado en video');
  }

  for (final tag in tags('text-track')) {
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return invalid('tag text-track vacío en video');
    }
    // WebVTT link: ["text-track", url, type?, language?]. The
    // other spec form (an encoded kind 6000 event) is not a URL
    // and is only required non-empty, with no invented shape.
    if (_isValidWebUrl(tag[1])) {
      if (tag.length > 4 ||
          (tag.length >= 3 &&
              !const {
                'captions',
                'subtitles',
                'chapters',
                'metadata',
              }.contains(tag[2])) ||
          (tag.length == 4 && !_language.hasMatch(tag[3]))) {
        return invalid(
          'text-track debe ser URL con tipo captions/subtitles/'
          'chapters/metadata e idioma opcionales',
        );
      }
    }
  }

  for (final tag in tags('segment')) {
    if (tag.length < 4 || tag.length > 5) {
      return invalid(
        'segment debe ser [segment, inicio, fin, título, '
        'miniatura?]',
      );
    }
    final start = _segmentMillis(tag[1]);
    final end = _segmentMillis(tag[2]);
    if (start == null || end == null || end <= start) {
      return invalid(
        'segment con inicio/fin que no son HH:MM:SS.sss con '
        'fin posterior',
      );
    }
    if (tag[3].trim().isEmpty) {
      return invalid('segment sin título');
    }
    if (tag.length == 5 && !_isValidWebUrl(tag[4])) {
      return invalid('miniatura de segment no es URL http(s)');
    }
  }

  final participants = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
      return invalid(
        'participante p de video debe ser pubkey hex64 con relay '
        'hint opcional',
      );
    }
    if (!participants.add(tag[1])) {
      return invalid('participante p repetido en video');
    }
    if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
      return invalid('relay hint de p en video no es ws(s)');
    }
  }

  final origins = tags('origin');
  if (origins.length > 1) {
    return invalid('tag origin duplicado en video');
  }
  if (origins.isNotEmpty) {
    final tag = origins.single;
    if (tag.length < 3 ||
        tag.length > 5 ||
        tag[1].trim().isEmpty ||
        tag[2].trim().isEmpty ||
        (tag.length >= 4 && tag[3].isNotEmpty && !_isValidWebUrl(tag[3]))) {
      return invalid(
        'origin debe ser [origin, plataforma, id externo, '
        'url original?, metadata?]',
      );
    }
  }
  return null;
}
