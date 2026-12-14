/// NIP-92 Metadata de adjuntos (`imeta`), parte relay: tag
/// variádico donde cada entrada es un par clave/valor separado
/// por un espacio (`"url https://…"`, `"m image/jpeg"`,
/// `"alt texto con espacios"`). Cada `imeta` MUST tener `url`
/// y al menos otro campo; puede traer cualquier campo de
/// NIP-94 (`m`/`x`/`ox`/`size`/`dim`/`magnet`/`i`/`blurhash`/
/// `thumb`/`image`/`summary`/`alt`/`fallback`/`service`), que
/// se valida con la misma forma que en kind 1063
/// (lib/archivo.dart). `fallback`/`image`/`thumb` pueden
/// repetirse con valores distintos (copias alternativas);
/// el resto es de a uno por tag. También se validan
/// `duration`/`bitrate`/`waveform`, campos `imeta` que definen
/// NIP-71 (validada en lib/video.dart) y NIP-A0 (validada en
/// lib/voz.dart).
/// Campos desconocidos pasan: otra NIP puede agregar los
/// suyos y rechazarlos rompería adjuntos válidos.
///
/// Que la `url` aparezca en el content es SHOULD, no MUST
/// (el cliente MAY ignorar el `imeta` que no matchea ninguna
/// URL del content; en kind 0 matchea contra `picture`/
/// `banner` del JSON, y en kinds de media el adjunto es el
/// contenido), así que el relay no lo exige. Sí se exige el
/// otro SHOULD de la spec, un solo `imeta` por URL en el
/// evento: dos tags para la misma URL dejan metadata
/// contradictoria sin forma de saber cuál manda.
/// El relay no descarga el archivo ni verifica el hash.
library;

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _infohash = RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$');
final _mime = RegExp(r"^[a-z0-9!#$&^_.+\-]+/[a-z0-9!#$&^_.+\-]+"
    r'(\s*;\s*[a-z0-9!#$&^_.+\-]+=[^;\s]+)*$');
final _dim = RegExp(r'^[1-9][0-9]*x[1-9][0-9]*$');
final _digitos = RegExp(r'^[0-9]+$');
final _servicio = RegExp(r'^[A-Za-z0-9._\-]+$');
final _clave = RegExp(r'^[a-z][a-z0-9_\-]*$');
final _duracion = RegExp(r'^[0-9]+(\.[0-9]+)?$');

/// Campos de a uno por tag `imeta`; `fallback`/`image`/`thumb`
/// admiten copias alternativas y los desconocidos pasan.
const _singulares = {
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

bool _urlWebValida(String valor) {
  final uri = Uri.tryParse(valor);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Forma del valor según el campo; null si está bien o si el
/// campo es desconocido (pasa, ver arriba).
String? _motivoValor(String clave, String valor) {
  String invalido(String forma) =>
      'invalid: campo $clave de imeta debe ser $forma (NIP-92)';
  switch (clave) {
    case 'url':
    case 'fallback':
      return _urlWebValida(valor) ? null : invalido('URL http(s)');
    case 'thumb':
    case 'image':
      // Como en NIP-94: URL y, opcional, su SHA-256 hex64.
      final partes = valor.split(' ');
      if (partes.length > 2 || !_urlWebValida(partes[0])) {
        return invalido('URL http(s) con SHA-256 hex64 opcional');
      }
      if (partes.length == 2 && !_hex64.hasMatch(partes[1])) {
        return invalido('URL http(s) con SHA-256 hex64 opcional');
      }
      return null;
    case 'm':
      // Excepción: el ejemplo HLS de NIP-71 escribe
      // application/x-mpegURL con mayúsculas; el resto del
      // MIME sigue en minúscula como manda NIP-94.
      return _mime.hasMatch(valor) || valor == 'application/x-mpegURL'
          ? null
          : invalido('MIME en minúscula');
    case 'x':
    case 'ox':
      return _hex64.hasMatch(valor) ? null : invalido('SHA-256 hex64');
    case 'size':
    case 'bitrate':
      return _digitos.hasMatch(valor) ? null : invalido('entero sin signo');
    case 'dim':
      return _dim.hasMatch(valor)
          ? null
          : invalido('dimensiones <ancho>x<alto>');
    case 'magnet':
      return valor.startsWith('magnet:?') && valor.contains('xt=urn:btih:')
          ? null
          : invalido('URI magnet con xt=urn:btih:');
    case 'i':
      return _infohash.hasMatch(valor)
          ? null
          : invalido('infohash hex40 o hex64');
    case 'blurhash':
      return valor.contains(' ') ? invalido('blurhash sin espacios') : null;
    case 'service':
      return _servicio.hasMatch(valor) ? null : invalido('tipo de servicio');
    case 'duration':
      return _duracion.hasMatch(valor)
          ? null
          : invalido('duración en segundos, no negativa');
    case 'waveform':
      final amplitudes = valor.split(' ');
      return amplitudes.every(_digitos.hasMatch)
          ? null
          : invalido('amplitudes enteras separadas por espacio');
    case 'summary':
    case 'alt':
      return null; // texto libre, ya se exigió no vacío
    default:
      return null;
  }
}

/// null si el evento no trae `imeta` o si todos están bien.
String? motivoImetaInvalido(Evento evento) {
  if (!evento.tieneTag('imeta')) return null;
  final urls = <String>{};
  for (final tag in evento.tags) {
    if (tag.isEmpty || tag[0] != 'imeta') continue;
    final entradas = tag.sublist(1);
    if (entradas.length < 2) {
      return 'invalid: tag imeta exige url y al menos otro '
          'campo (NIP-92)';
    }
    final vistos = <String>{};
    final copias = <String>{};
    String? url;
    for (final entrada in entradas) {
      final corte = entrada.indexOf(' ');
      if (corte <= 0) {
        return 'invalid: entrada de imeta debe ser "clave valor" '
            'separado por un espacio (NIP-92)';
      }
      final clave = entrada.substring(0, corte);
      final valor = entrada.substring(corte + 1);
      if (!_clave.hasMatch(clave) || valor.isEmpty || valor.trim() != valor) {
        return 'invalid: entrada de imeta debe ser "clave valor" '
            'con clave en minúscula y valor no vacío (NIP-92)';
      }
      if (_singulares.contains(clave) && !vistos.add(clave)) {
        return 'invalid: campo $clave repetido en un tag imeta '
            '(NIP-92)';
      }
      // Salvo texto libre (alt/summary), waveform y los
      // parámetros del MIME, el valor es un solo token; en
      // thumb/image el segundo token es el hash opcional.
      if (!const {'alt', 'summary', 'waveform', 'm', 'thumb', 'image'}
              .contains(clave) &&
          _singulares.contains(clave) &&
          valor.contains(' ')) {
        return 'invalid: campo $clave de imeta no admite '
            'espacios en el valor (NIP-92)';
      }
      final motivo = _motivoValor(clave, valor);
      if (motivo != null) return motivo;
      if (clave == 'url') url = valor;
      if (const {'fallback', 'image', 'thumb'}.contains(clave) &&
          !copias.add('$clave $valor')) {
        return 'invalid: campo $clave repetido con el mismo '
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
    for (final entrada in entradas) {
      if (entrada == 'fallback $url') {
        return 'invalid: fallback de imeta igual a url (NIP-92)';
      }
    }
  }
  return null;
}
