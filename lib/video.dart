/// NIP-71 eventos de video, parte relay: kind 21 (normal) y
/// 22 (corto) regulares, 34235/34236 direccionables con tag
/// `d` (editables: reemplazo por autor+kind+`d`, filtros
/// `#d`/`#t`/`#p` ya los resuelven NIP-01/SQLite). El content
/// es resumen/descripción y puede ir vacío; el video vive en
/// los tags `imeta` de NIP-92 (forma ya validada en
/// lib/imeta.dart, incluidos `duration`/`bitrate`/`waveform`
/// que define esta NIP).
///
/// Acá se exige lo que la spec marca requerido y la forma de
/// lo opcional conocido: `title` único no vacío, `d` único no
/// vacío en direccionables, al menos un `imeta` y al menos una
/// variante de video (cada `imeta` con `m`: `video/*`, HLS
/// `application/x-mpegurl` o pista `audio/*`; `waveform` solo
/// en audio y `l` de pista con idioma/estándar/`ov` bien
/// formado), `published_at`/`duration` numéricos,
/// `text-track`/`segment`/`p`/`origin` con su forma y
/// `alt`/`content-warning` únicos. `t`/`r` los valida NIP-24.
///
/// No se exige orientación ni duración según el kind: la spec
/// dice que nada impide un corto largo u horizontal, es una
/// distinción de estilo del cliente. Tags desconocidos pasan
/// (otra NIP puede agregar los suyos) y el relay no descarga
/// el video ni verifica hashes, eso es del cliente.
///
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

import 'evento.dart';

/// Kinds de video NIP-71: 21 normal, 22 corto, 34235/34236
/// direccionables.
///
/// NIP-71 video kinds: 21 normal, 22 short, 34235/34236
/// addressable.
const kindsVideo = {21, 22, 34235, 34236};

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _digitos = RegExp(r'^[0-9]+$');
final _duracion = RegExp(r'^[0-9]+(\.[0-9]+)?$');
final _idioma = RegExp(r'^[a-z]{2,3}(-[A-Za-z0-9]+)*$');
final _segmento =
    RegExp(r'^([0-9]{2,}):([0-5][0-9]):([0-5][0-9])\.([0-9]{3})$');

bool _urlWebValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

bool _urlRelayValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Milisegundos de un timestamp `HH:MM:SS.sss`, o null.
int? _milisSegmento(String valor) {
  final m = _segmento.firstMatch(valor);
  if (m == null) return null;
  return ((int.parse(m[1]!) * 60 + int.parse(m[2]!)) * 60 + int.parse(m[3]!)) *
          1000 +
      int.parse(m[4]!);
}

/// null si no es video o si está bien formado; motivo si no.
/// Corre después de NIP-92: cada `imeta` ya es "clave valor"
/// con `url` y campos conocidos con su forma.
///
/// Returns null when the event is not a video or is well
/// formed; otherwise the rejection reason. Runs after
/// NIP-92: each `imeta` is already "key value" entries with
/// a `url` and known fields in their proper shape.
String? motivoVideoInvalido(Evento evento) {
  if (!kindsVideo.contains(evento.kind)) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-71)';

  final direccionable = evento.kind >= 30000;
  final ds = tags('d');
  if (direccionable &&
      (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty)) {
    return invalido('video direccionable kind ${evento.kind} exige exactamente '
        'un tag d no vacío');
  }
  if (!direccionable && ds.length > 1) {
    return invalido('tag d duplicado en video kind ${evento.kind}');
  }

  final titulos = tags('title');
  if (titulos.length != 1 ||
      titulos.single.length < 2 ||
      titulos.single[1].trim().isEmpty) {
    return invalido('video exige exactamente un tag title no vacío');
  }

  // Variantes: al menos un imeta, cada uno con m de video,
  // HLS o pista de audio, y al menos una variante de video.
  final imetas = tags('imeta');
  if (imetas.isEmpty) {
    return invalido('video sin tag imeta con la variante');
  }
  var hayVideo = false;
  for (final imeta in imetas) {
    final campos = <String, String>{};
    for (final entrada in imeta.sublist(1)) {
      final corte = entrada.indexOf(' ');
      if (corte > 0) {
        campos[entrada.substring(0, corte)] = entrada.substring(corte + 1);
      }
    }
    final mime = campos['m'];
    if (mime == null) {
      return invalido('imeta de video sin campo m');
    }
    final esVideo = mime.startsWith('video/') ||
        mime == 'application/x-mpegurl' ||
        mime == 'application/x-mpegURL' ||
        mime == 'application/vnd.apple.mpegurl';
    final esAudio = mime.startsWith('audio/');
    if (!esVideo && !esAudio) {
      return invalido(
          'imeta de video con m que no es video, HLS ni audio: $mime');
    }
    if (esVideo) hayVideo = true;
    if (campos.containsKey('waveform') && !esAudio) {
      return invalido('waveform de imeta solo va en pista de audio');
    }
    final pista = campos['l'];
    if (pista != null) {
      final partes = pista.split(' ');
      final resto = partes.sublist(1);
      if (!_idioma.hasMatch(partes.first) ||
          resto.any((p) => !const {
                'ISO-639-1',
                'ISO-639-2',
                'ISO-639-3',
                'ov',
              }.contains(p)) ||
          resto.toSet().length != resto.length ||
          (resto.contains('ov') && resto.last != 'ov')) {
        return invalido(
            'campo l de imeta debe ser "<idioma> [ISO-639-1] [ov]"');
      }
    }
  }
  if (!hayVideo) {
    return invalido('video sin variante de video, solo audio');
  }

  for (final nombre in ['published_at', 'duration', 'alt']) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1) {
      return invalido('tag $nombre duplicado en video');
    }
    if (encontrados.isEmpty) continue;
    final tag = encontrados.single;
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return invalido('tag $nombre vacío en video');
    }
    if (nombre == 'published_at' && !_digitos.hasMatch(tag[1])) {
      return invalido('published_at de video no es timestamp unix en segundos');
    }
    if (nombre == 'duration' && !_duracion.hasMatch(tag[1])) {
      return invalido('duration de video no es segundos no negativos');
    }
  }

  final avisos = tags('content-warning');
  if (avisos.length > 1) {
    return invalido('tag content-warning duplicado en video');
  }

  for (final tag in tags('text-track')) {
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return invalido('tag text-track vacío en video');
    }
    // Link WebVTT: ["text-track", url, tipo?, idioma?]. La otra
    // forma de la spec (evento kind 6000 codificado) no es URL
    // y solo se le exige no vacía, sin inventarle forma.
    if (_urlWebValida(tag[1])) {
      if (tag.length > 4 ||
          (tag.length >= 3 &&
              !const {'captions', 'subtitles', 'chapters', 'metadata'}
                  .contains(tag[2])) ||
          (tag.length == 4 && !_idioma.hasMatch(tag[3]))) {
        return invalido('text-track debe ser URL con tipo captions/subtitles/'
            'chapters/metadata e idioma opcionales');
      }
    }
  }

  for (final tag in tags('segment')) {
    if (tag.length < 4 || tag.length > 5) {
      return invalido('segment debe ser [segment, inicio, fin, título, '
          'miniatura?]');
    }
    final inicio = _milisSegmento(tag[1]);
    final fin = _milisSegmento(tag[2]);
    if (inicio == null || fin == null || fin <= inicio) {
      return invalido('segment con inicio/fin que no son HH:MM:SS.sss con '
          'fin posterior');
    }
    if (tag[3].trim().isEmpty) {
      return invalido('segment sin título');
    }
    if (tag.length == 5 && !_urlWebValida(tag[4])) {
      return invalido('miniatura de segment no es URL http(s)');
    }
  }

  final participantes = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 2 || tag.length > 3 || !_hex64.hasMatch(tag[1])) {
      return invalido('participante p de video debe ser pubkey hex64 con relay '
          'hint opcional');
    }
    if (!participantes.add(tag[1])) {
      return invalido('participante p repetido en video');
    }
    if (tag.length == 3 && !_urlRelayValida(tag[2])) {
      return invalido('relay hint de p en video no es ws(s)');
    }
  }

  final origenes = tags('origin');
  if (origenes.length > 1) {
    return invalido('tag origin duplicado en video');
  }
  if (origenes.isNotEmpty) {
    final tag = origenes.single;
    if (tag.length < 3 ||
        tag.length > 5 ||
        tag[1].trim().isEmpty ||
        tag[2].trim().isEmpty ||
        (tag.length >= 4 && tag[3].isNotEmpty && !_urlWebValida(tag[3]))) {
      return invalido('origin debe ser [origin, plataforma, id externo, '
          'url original?, metadata?]');
    }
  }
  return null;
}
