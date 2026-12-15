/// NIP-94 Metadata de archivos, parte relay: kind 1063 con la
/// descripción en `content` y tags `url`/`m`/`x`/`ox`
/// obligatorios (la spec los lista sin "(optional)": URL de
/// descarga, MIME en minúscula, SHA-256 del archivo y SHA-256
/// del original antes de transformar). Opcionales: `size`
/// (bytes), `dim` (`<ancho>x<alto>`), `magnet` (URI magnet con
/// `xt=urn:btih:`), `i` (infohash torrent hex40/hex64),
/// `blurhash`, `thumb`/`image` (URL + SHA-256 opcional como
/// tercer elemento), `summary`, `alt`, `fallback` (cero o más
/// URL alternativas, sin repetir ni repetir la principal) y
/// `service` (tipo de servicio, p. ej. `nip96`).
///
/// El relay valida la forma y guarda/difunde; no descarga el
/// archivo ni comprueba que el hash coincida con el contenido
/// real (eso es del cliente al bajarlo). `url`/`thumb`/`image`/
/// `fallback` se exigen http(s) con host, como el resto de URL
/// web del relay. Los tags de una letra (`m`, `x`, `i`) quedan
/// indexados en SQLite, así se puede filtrar por `#x`/`#m`/`#i`.
///
/// English: NIP-94 file metadata, relay side. A kind 1063 event
/// carries the file description in `content` and must have
/// exactly one each of the `url` (http(s) download URL), `m`
/// (lowercase MIME type), `x` (SHA-256 of the file) and `ox`
/// (SHA-256 of the original, before any transformation) tags.
/// Optional single tags: `size` (bytes), `dim` (width x height),
/// `magnet` (magnet URI with `xt=urn:btih:`), `i` (torrent
/// infohash, hex40 or hex64), `blurhash`, `thumb`/`image`
/// (http(s) URL plus an optional SHA-256 as third element),
/// `summary`, `alt` and `service` (e.g. `nip96`). Any number of
/// `fallback` tags may list alternative download URLs, without
/// repeating each other or the main `url`.
///
/// The relay only validates the shape, then stores and relays
/// the event: it never downloads the file nor checks that the
/// hash matches the real content (that is the client's job when
/// downloading). The one-letter tags (`m`, `x`, `i`) are indexed
/// in SQLite, so clients can filter by `#x`/`#m`/`#i`.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _infohash = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');
// MIME en minúscula (la spec: "they should be lowercase"), con
// parámetros opcionales tipo `text/plain; charset=utf-8`.
// English: lowercase MIME type, with optional parameters such
// as `text/plain; charset=utf-8`.
final _mime = RegExp(r"^[a-z0-9!#$&^_.+\-]+/[a-z0-9!#$&^_.+\-]+"
    r'(\s*;\s*[a-z0-9!#$&^_.+\-]+=[^;\s]+)*$');
final _dim = RegExp(r'^[1-9][0-9]*x[1-9][0-9]*$');
final _digitos = RegExp(r'^[0-9]+$');
final _sinEspacios = RegExp(r'^\S+$');
final _servicio = RegExp(r'^[A-Za-z0-9._\-]+$');

bool _urlWebValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// null si no es metadata de archivo o si está bien formada.
///
/// English: returns `null` when [evento] is not file metadata
/// (its kind is not 1063) or when the kind 1063 event is well
/// formed per NIP-94; otherwise returns a human-readable
/// `invalid: ...` reason the relay can send back to the client.
String? motivoArchivoInvalido(Evento evento) {
  if (evento.kind != 1063) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  String? unico(String nombre, bool Function(String) valido, String forma) {
    final encontrados = tags(nombre);
    if (encontrados.length != 1 ||
        encontrados.single.length < 2 ||
        !valido(encontrados.single[1])) {
      return 'invalid: metadata kind 1063 exige exactamente un '
          'tag $nombre con $forma (NIP-94)';
    }
    return null;
  }

  String? opcional(String nombre, bool Function(String) valido, String forma) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1 ||
        (encontrados.isNotEmpty &&
            (encontrados.single.length < 2 ||
                !valido(encontrados.single[1])))) {
      return 'invalid: tag $nombre de kind 1063 debe ser a lo '
          'sumo uno con $forma (NIP-94)';
    }
    return null;
  }

  final motivo = unico('url', _urlWebValida, 'URL http(s) de descarga') ??
      unico('m', _mime.hasMatch, 'MIME en minúscula') ??
      unico('x', _hex64.hasMatch, 'SHA-256 hex64 del archivo') ??
      unico('ox', _hex64.hasMatch, 'SHA-256 hex64 del original') ??
      opcional('size', (v) => _digitos.hasMatch(v), 'tamaño en bytes') ??
      opcional('dim', _dim.hasMatch, 'dimensiones <ancho>x<alto>') ??
      opcional(
          'magnet',
          (v) => v.startsWith('magnet:?') && v.contains('xt=urn:btih:'),
          'URI magnet con xt=urn:btih:') ??
      opcional('i', _infohash.hasMatch, 'infohash hex40 o hex64') ??
      opcional('blurhash', _sinEspacios.hasMatch, 'blurhash sin espacios') ??
      opcional('summary', (v) => v.isNotEmpty, 'resumen no vacío') ??
      opcional('alt', (v) => v.isNotEmpty, 'descripción no vacía') ??
      opcional('service', _servicio.hasMatch, 'tipo de servicio');
  if (motivo != null) return motivo;

  for (final nombre in const ['thumb', 'image']) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1) {
      return 'invalid: más de un tag $nombre en kind 1063 (NIP-94)';
    }
    if (encontrados.isEmpty) continue;
    final t = encontrados.single;
    if (t.length < 2 || !_urlWebValida(t[1])) {
      return 'invalid: tag $nombre de kind 1063 debe ser URL '
          'http(s) (NIP-94)';
    }
    if (t.length >= 3 && !_hex64.hasMatch(t[2])) {
      return 'invalid: tercer elemento de $nombre debe ser el '
          'SHA-256 hex64 (NIP-94)';
    }
  }

  final url = tags('url').single[1];
  final fallbacks = <String>{};
  for (final t in tags('fallback')) {
    if (t.length < 2 || !_urlWebValida(t[1])) {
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
