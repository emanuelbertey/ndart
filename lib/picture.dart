/// NIP-68 feeds de fotos, parte relay: kind 20 regular, la
/// foto es el centro y vive afuera, referenciada por tags
/// `imeta` de NIP-92 (forma ya validada en lib/imeta.dart).
/// Varios `imeta` = varias fotos en un mismo post; el
/// `content` es la descripción y puede ir vacío.
///
/// Acá se exige lo que la spec marca y la forma de lo
/// opcional conocido: `title` único no vacío, al menos un
/// `imeta` y cada uno con `m` de imagen aceptado (solo
/// apng/avif/gif/jpeg/png/webp, lista cerrada de la spec),
/// `annotate-user` dentro del `imeta` como
/// `<pubkey hex64>:<posX>:<posY>` con posiciones 0..1 y
/// `thumbhash` sin espacios. Los tags sueltos `m`/`x` que la
/// spec agrega para filtrar/consultar por hash, si vienen,
/// tienen que coincidir con los `m`/`x` de los `imeta`: un
/// `m`/`x` suelto que no es de ninguna foto del post deja
/// filtros `#m`/`#x` mintiendo. `p` etiquetados,
/// `content-warning`, `location` y `g` (geohash) con su
/// forma; `t` lo valida NIP-24 y `L`/`l` de idioma NIP-32.
/// Tags desconocidos pasan y el relay no descarga la foto
/// ni verifica el hash, eso es del cliente.
///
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

import 'evento.dart';

const _mimesFoto = {
  'image/apng',
  'image/avif',
  'image/gif',
  'image/jpeg',
  'image/png',
  'image/webp',
};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _posicion = RegExp(r'^(0(\.[0-9]+)?|1(\.0+)?)$');

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// null si no es foto o si está bien formada; motivo si no.
/// Corre después de NIP-92: cada `imeta` ya es "clave valor"
/// con `url` y campos conocidos con su forma.
///
/// Why [evento] is not a well-formed kind 20 photo post, or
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
String? invalidPictureReason(Evento evento) {
  if (evento.kind != 20) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-68)';

  final titulos = tags('title');
  if (titulos.length != 1 ||
      titulos.single.length < 2 ||
      titulos.single[1].trim().isEmpty) {
    return invalido('foto exige exactamente un tag title no vacío');
  }

  final imetas = tags('imeta');
  if (imetas.isEmpty) {
    return invalido('foto sin tag imeta con la imagen');
  }
  final mimes = <String>{};
  final hashes = <String>{};
  var todosConHash = true;
  for (final imeta in imetas) {
    String? mime;
    String? hash;
    for (final entrada in imeta.sublist(1)) {
      final corte = entrada.indexOf(' ');
      if (corte <= 0) continue; // ya lo rechazó NIP-92
      final clave = entrada.substring(0, corte);
      final valor = entrada.substring(corte + 1);
      if (clave == 'm') mime = valor;
      if (clave == 'x') hash = valor;
      if (clave == 'thumbhash' && valor.contains(' ')) {
        return invalido('thumbhash de imeta sin espacios');
      }
      if (clave == 'annotate-user') {
        final partes = valor.split(':');
        if (partes.length != 3 ||
            !_hex64.hasMatch(partes[0]) ||
            !_posicion.hasMatch(partes[1]) ||
            !_posicion.hasMatch(partes[2])) {
          return invalido('annotate-user de imeta debe ser '
              '"<pubkey hex64>:<posX 0..1>:<posY 0..1>"');
        }
      }
    }
    if (mime == null) {
      return invalido('imeta de foto sin campo m');
    }
    if (!_mimesFoto.contains(mime)) {
      return invalido('imeta de foto con m no aceptado: $mime '
          '(solo apng/avif/gif/jpeg/png/webp)');
    }
    mimes.add(mime);
    if (hash == null) {
      todosConHash = false;
    } else {
      hashes.add(hash);
    }
  }

  // Tags sueltos m/x para filtrar: si vienen, espejo exacto
  // de los imeta, sin repetir.
  // Loose m/x tags for filtering: when present, an exact
  // mirror of the imeta fields, with no repeats.
  final mSueltos = <String>{};
  for (final tag in tags('m')) {
    if (tag.length != 2 || !_mimesFoto.contains(tag[1])) {
      return invalido('tag m de foto debe ser un MIME de imagen '
          'aceptado (apng/avif/gif/jpeg/png/webp)');
    }
    if (!mSueltos.add(tag[1])) {
      return invalido('tag m repetido en foto');
    }
  }
  if (mSueltos.isNotEmpty &&
      (mSueltos.length != mimes.length || !mSueltos.containsAll(mimes))) {
    return invalido('tags m sueltos no coinciden con los m de '
        'los imeta de la foto');
  }
  final xSueltos = <String>{};
  for (final tag in tags('x')) {
    if (tag.length != 2 || !_hex64.hasMatch(tag[1])) {
      return invalido('tag x de foto debe ser SHA-256 hex64');
    }
    if (!xSueltos.add(tag[1])) {
      return invalido('tag x repetido en foto');
    }
  }
  if (xSueltos.isNotEmpty &&
      (!todosConHash ||
          xSueltos.length != hashes.length ||
          !xSueltos.containsAll(hashes))) {
    return invalido('tags x sueltos no coinciden con los x de '
        'los imeta de la foto');
  }

  final etiquetados = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
      return invalido('etiquetado p de foto debe ser pubkey hex64 '
          'con relay hint opcional');
    }
    if (!etiquetados.add(tag[1])) {
      return invalido('etiquetado p repetido en foto');
    }
    if (tag.length == 3 && !_urlRelayValida(tag[2])) {
      return invalido('relay hint de p en foto no es ws(s)');
    }
  }

  final avisos = tags('content-warning');
  if (avisos.length > 1 || (avisos.isNotEmpty && avisos.single.length > 2)) {
    return invalido('tag content-warning duplicado o con '
        'elementos de más en foto');
  }

  final lugares = tags('location');
  if (lugares.length > 1 ||
      (lugares.isNotEmpty &&
          (lugares.single.length != 2 || lugares.single[1].trim().isEmpty))) {
    return invalido('location de foto debe ser un solo tag con '
        'el lugar no vacío');
  }

  final geohashes = <String>{};
  for (final tag in tags('g')) {
    if (tag.length != 2 || !_geohash.hasMatch(tag[1])) {
      return invalido('tag g de foto debe ser un geohash');
    }
    if (!geohashes.add(tag[1])) {
      return invalido('tag g repetido en foto');
    }
  }
  return null;
}
