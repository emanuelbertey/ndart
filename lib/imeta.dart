/// NIP-92 media attachment metadata (`imeta`), relay side:
/// a variadic tag whose entries are space-separated
/// key/value pairs (`"url https://…"`, `"m image/jpeg"`,
/// `"alt text with spaces"`). Each `imeta` MUST carry
/// `url` plus at least one more field; it may carry any
/// NIP-94 field (`m`/`x`/`ox`/`size`/`dim`/`magnet`/`i`/
/// `blurhash`/`thumb`/`image`/`summary`/`alt`/`fallback`/
/// `service`), validated with the same shapes as kind
/// 1063 (lib/file.dart). `fallback`/`image`/`thumb`
/// may repeat with different values (alternative copies);
/// every other field appears at most once per tag. The
/// `duration`/`bitrate`/`waveform` fields defined by
/// NIP-71 (lib/video.dart) and NIP-A0 (lib/voice.dart) are
/// validated too. Unknown fields pass through: another
/// NIP may add its own, and rejecting them would break
/// valid attachments.
///
/// Having the `url` also appear in the content is a
/// SHOULD, not a MUST (a client MAY ignore an `imeta`
/// matching no content URL; in kind 0 it matches the
/// `picture`/`banner` JSON fields, and in media kinds
/// the attachment is the content), so the relay does not
/// require it. It does enforce the spec's other SHOULD,
/// one `imeta` per URL in the event: two tags for the
/// same URL leave contradictory metadata with no way to
/// tell which one wins. The relay never downloads the
/// file or verifies its hash.
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _infohash = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');
final _mime = RegExp(
  r"^[a-z0-9!#$&^_.+\-]+/[a-z0-9!#$&^_.+\-]+"
  r'(\s*;\s*[a-z0-9!#$&^_.+\-]+=[^;\s]+)*$',
);
final _dim = RegExp(r'^[1-9][0-9]*x[1-9][0-9]*$');
final _digits = RegExp(r'^[0-9]+$');
final _service = RegExp(r'^[A-Za-z0-9._\-]+$');
final _key = RegExp(r'^[a-z][a-z0-9_\-]*$');
final _duration = RegExp(r'^[0-9]+(\.[0-9]+)?$');

/// Fields allowed once per `imeta` tag; `fallback`,
/// `image` and `thumb` allow alternative copies, and
/// unknown fields pass through.
const _singleUse = {
  'url',
  'm',
  'x',
  'ox',
  'size',
  'dim',
  'magnet',
  'i',
  'blurhash',
  'summary',
  'alt',
  'service',
  'duration',
  'bitrate',
  'waveform',
};

bool _isValidWebUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Checks a value's shape for its field; returns `null`
/// when it is fine, or when the field is unknown (those
/// pass through, see above).
String? _valueReason(String key, String value) {
  String invalid(String shape) =>
      'invalid: campo $key de imeta debe ser $shape (NIP-92)';
  switch (key) {
    case 'url':
    case 'fallback':
      return _isValidWebUrl(value) ? null : invalid('URL http(s)');
    case 'thumb':
    case 'image':
      // As in NIP-94: a URL and, optionally, its SHA-256 hex64.
      final parts = value.split(' ');
      if (parts.length > 2 || !_isValidWebUrl(parts[0])) {
        return invalid('URL http(s) con SHA-256 hex64 opcional');
      }
      if (parts.length == 2 && !_hex64.hasMatch(parts[1])) {
        return invalid('URL http(s) con SHA-256 hex64 opcional');
      }
      return null;
    case 'm':
      // Exception: the NIP-71 HLS example writes
      // application/x-mpegURL with capitals; the rest of
      // the MIME stays lowercase as NIP-94 mandates.
      return _mime.hasMatch(value) || value == 'application/x-mpegURL'
          ? null
          : invalid('MIME en minúscula');
    case 'x':
    case 'ox':
      return _hex64.hasMatch(value) ? null : invalid('SHA-256 hex64');
    case 'size':
    case 'bitrate':
      return _digits.hasMatch(value) ? null : invalid('entero sin signo');
    case 'dim':
      return _dim.hasMatch(value)
          ? null
          : invalid('dimensiones <ancho>x<alto>');
    case 'magnet':
      return value.startsWith('magnet:?') && value.contains('xt=urn:btih:')
          ? null
          : invalid('URI magnet con xt=urn:btih:');
    case 'i':
      return _infohash.hasMatch(value)
          ? null
          : invalid('infohash hex40 o hex64');
    case 'blurhash':
      return value.contains(' ') ? invalid('blurhash sin espacios') : null;
    case 'service':
      return _service.hasMatch(value) ? null : invalid('tipo de servicio');
    case 'duration':
      return _duration.hasMatch(value)
          ? null
          : invalid('duración en segundos, no negativa');
    case 'waveform':
      final amplitudes = value.split(' ');
      return amplitudes.every(_digits.hasMatch)
          ? null
          : invalid('amplitudes enteras separadas por espacio');
    case 'summary':
    case 'alt':
      return null; // free text, already required non-empty
    default:
      return null;
  }
}

/// Validates every `imeta` tag (NIP-92) on [event].
///
/// Returns `null` when the event carries no `imeta` tag
/// or when all of them are well formed. Otherwise it
/// returns the rejection reason to send back to the
/// client: an entry that is not a `"key value"` pair, a
/// missing `url`, `url` with no other field, a repeated
/// single-use field, a malformed field value (MIME type,
/// SHA-256, dimensions, magnet URI, and so on), two
/// `imeta` tags for the same URL, or a `fallback` equal
/// to the `url`. Unknown fields are accepted, and the
/// relay never downloads the attachment.
String? invalidImetaReason(Event event) {
  if (!event.hasTag('imeta')) return null;
  final urls = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty || tag[0] != 'imeta') continue;
    final entries = tag.sublist(1);
    if (entries.length < 2) {
      return 'invalid: tag imeta exige url y al menos otro '
          'campo (NIP-92)';
    }
    final seen = <String>{};
    final copies = <String>{};
    String? url;
    for (final entry in entries) {
      final split = entry.indexOf(' ');
      if (split <= 0) {
        return 'invalid: entrada de imeta debe ser "clave valor" '
            'separado por un espacio (NIP-92)';
      }
      final key = entry.substring(0, split);
      final value = entry.substring(split + 1);
      if (!_key.hasMatch(key) || value.isEmpty || value.trim() != value) {
        return 'invalid: entrada de imeta debe ser "clave valor" '
            'con clave en minúscula y valor no vacío (NIP-92)';
      }
      if (_singleUse.contains(key) && !seen.add(key)) {
        return 'invalid: campo $key repetido en un tag imeta '
            '(NIP-92)';
      }
      // Except for free text (alt/summary), waveform and
      // MIME parameters, the value is a single token; in
      // thumb/image the second token is the optional hash.
      if (!const {
            'alt',
            'summary',
            'waveform',
            'm',
            'thumb',
            'image',
          }.contains(key) &&
          _singleUse.contains(key) &&
          value.contains(' ')) {
        return 'invalid: campo $key de imeta no admite '
            'espacios en el valor (NIP-92)';
      }
      final reason = _valueReason(key, value);
      if (reason != null) return reason;
      if (key == 'url') url = value;
      if (const {'fallback', 'image', 'thumb'}.contains(key) &&
          !copies.add('$key $value')) {
        return 'invalid: campo $key repetido con el mismo '
            'valor en un tag imeta (NIP-92)';
      }
    }
    if (url == null) {
      return 'invalid: tag imeta sin campo url (NIP-92)';
    }
    if (!urls.add(url)) {
      return 'invalid: más de un tag imeta para la misma url '
          '(NIP-92)';
    }
    for (final entry in entries) {
      if (entry == 'fallback $url') {
        return 'invalid: fallback de imeta igual a url (NIP-92)';
      }
    }
  }
  return null;
}
