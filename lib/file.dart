/// NIP-94 file metadata, relay side. A kind 1063 event
/// carries the file description in `content` and must have
/// exactly one each of the `url` (http(s) download URL), `m`
/// (lowercase MIME type), `x` (SHA-256 of the file) and `ox`
/// (SHA-256 of the original, before any transformation) tags:
/// the spec lists them without "(optional)". Optional single
/// tags: `size` (bytes), `dim` (width x height), `magnet`
/// (magnet URI with `xt=urn:btih:`), `i` (torrent infohash,
/// hex40 or hex64), `blurhash`, `thumb`/`image` (http(s) URL
/// plus an optional SHA-256 as third element), `summary`,
/// `alt` and `service` (service type, e.g. `nip96`). Any
/// number of `fallback` tags may list alternative download
/// URLs, without repeating each other or the main `url`.
///
/// The relay only validates the shape, then stores and relays
/// the event: it never downloads the file nor checks that the
/// hash matches the real content (that is the client's job when
/// downloading). `url`/`thumb`/`image`/`fallback` must be
/// http(s) with a host, like the relay's other web URLs. The
/// one-letter tags (`m`, `x`, `i`) are indexed in SQLite, so
/// clients can filter by `#x`/`#m`/`#i`.
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _infohash = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');
// Lowercase MIME type (the spec: "they should be lowercase"),
// with optional parameters such as `text/plain; charset=utf-8`.
final _mime = RegExp(
  r"^[a-z0-9!#$&^_.+\-]+/[a-z0-9!#$&^_.+\-]+"
  r'(\s*;\s*[a-z0-9!#$&^_.+\-]+=[^;\s]+)*$',
);
final _dim = RegExp(r'^[1-9][0-9]*x[1-9][0-9]*$');
final _digits = RegExp(r'^[0-9]+$');
final _noSpaces = RegExp(r'^\S+$');
final _service = RegExp(r'^[A-Za-z0-9._\-]+$');

bool _isValidWebUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Returns `null` when [event] is not file metadata (its kind
/// is not 1063) or when the kind 1063 event is well formed per
/// NIP-94; otherwise returns a human-readable `invalid: ...`
/// reason the relay can send back to the client.
String? invalidFileReason(Event event) {
  if (event.kind != 1063) return null;
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];

  String? requiredSingle(
    String name,
    bool Function(String) isValid,
    String form,
  ) {
    final found = tags(name);
    if (found.length != 1 ||
        found.single.length < 2 ||
        !isValid(found.single[1])) {
      return 'invalid: metadata kind 1063 exige exactamente un '
          'tag $name con $form (NIP-94)';
    }
    return null;
  }

  String? optionalSingle(
    String name,
    bool Function(String) isValid,
    String form,
  ) {
    final found = tags(name);
    if (found.length > 1 ||
        (found.isNotEmpty &&
            (found.single.length < 2 || !isValid(found.single[1])))) {
      return 'invalid: tag $name de kind 1063 debe ser a lo '
          'sumo uno con $form (NIP-94)';
    }
    return null;
  }

  final reason =
      requiredSingle('url', _isValidWebUrl, 'URL http(s) de descarga') ??
      requiredSingle('m', _mime.hasMatch, 'MIME en minúscula') ??
      requiredSingle('x', _hex64.hasMatch, 'SHA-256 hex64 del archivo') ??
      requiredSingle('ox', _hex64.hasMatch, 'SHA-256 hex64 del original') ??
      optionalSingle('size', (v) => _digits.hasMatch(v), 'tamaño en bytes') ??
      optionalSingle('dim', _dim.hasMatch, 'dimensiones <ancho>x<alto>') ??
      optionalSingle(
        'magnet',
        (v) => v.startsWith('magnet:?') && v.contains('xt=urn:btih:'),
        'URI magnet con xt=urn:btih:',
      ) ??
      optionalSingle('i', _infohash.hasMatch, 'infohash hex40 o hex64') ??
      optionalSingle('blurhash', _noSpaces.hasMatch, 'blurhash sin espacios') ??
      optionalSingle('summary', (v) => v.isNotEmpty, 'resumen no vacío') ??
      optionalSingle('alt', (v) => v.isNotEmpty, 'descripción no vacía') ??
      optionalSingle('service', _service.hasMatch, 'tipo de servicio');
  if (reason != null) return reason;

  for (final name in const ['thumb', 'image']) {
    final found = tags(name);
    if (found.length > 1) {
      return 'invalid: más de un tag $name en kind 1063 (NIP-94)';
    }
    if (found.isEmpty) continue;
    final t = found.single;
    if (t.length < 2 || !_isValidWebUrl(t[1])) {
      return 'invalid: tag $name de kind 1063 debe ser URL '
          'http(s) (NIP-94)';
    }
    if (t.length >= 3 && !_hex64.hasMatch(t[2])) {
      return 'invalid: tercer elemento de $name debe ser el '
          'SHA-256 hex64 (NIP-94)';
    }
  }

  final url = tags('url').single[1];
  final fallbacks = <String>{};
  for (final t in tags('fallback')) {
    if (t.length < 2 || !_isValidWebUrl(t[1])) {
      return 'invalid: tag fallback de kind 1063 debe ser URL '
          'http(s) (NIP-94)';
    }
    if (t[1] == url || !fallbacks.add(t[1])) {
      return 'invalid: tag fallback repetido o igual a url en '
          'kind 1063 (NIP-94)';
    }
  }
  return null;
}
