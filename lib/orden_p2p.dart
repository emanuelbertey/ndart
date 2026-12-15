/// NIP-69, parte relay: orden P2P kind 38383 (direccionable,
/// el reemplazo por autor+kind+`d` y los filtros `#d`/`#k`/
/// `#f`/`#s`/`#y`/`#z`/`#g` ya los resuelven NIP-01/SQLite;
/// acá solo se valida la forma).
///
/// Obligatorios según la spec (`<tag>`): `d` id de la orden,
/// `k` sell/buy, `f` moneda ISO 4217, `s` estado, `amt`
/// satoshis (0 = se cotiza al aceptar), `fa` monto fiat (dos
/// valores = rango mínimo/máximo), `pm` métodos de pago,
/// `premium` porcentaje, `network`, `layer`, `expires_at`
/// (cuándo deja de estar pending), `expiration` (cuándo el
/// relay la borra, NIP-40), `y` plataforma y `z` = `order`.
/// Opcionales (`[tag]`): `source` URL, `rating` JSON,
/// `name`, `g` geohash y `bond` depósito. `content` va vacío:
/// la orden entera vive en los tags.
///
/// La spec se contradice en `pm`: el texto dice métodos
/// separados por coma y el ejemplo los pone como elementos
/// extra del tag; se aceptan las dos formas. Tags
/// desconocidos pasan: cada plataforma agrega los suyos.
///
/// NIP-69, relay side: a peer-to-peer order, kind 38383
/// (addressable, so replacement by author, kind and `d`, and
/// the `#d`/`#k`/`#f`/`#s`/`#y`/`#z`/`#g` filters, are
/// already handled by NIP-01/SQLite; only the shape is
/// validated here).
///
/// Required by the spec: `d` order id, `k` sell/buy, `f`
/// ISO 4217 currency, `s` status, `amt` satoshis (0 means
/// quoted on acceptance), `fa` fiat amount (two values mean
/// a minimum/maximum range), `pm` payment methods,
/// `premium` percentage, `network`, `layer`, `expires_at`
/// (when it stops being pending), `expiration` (when the
/// relay deletes it, NIP-40), `y` platform and `z` set to
/// `order`. Optional: `source` URL, `rating` JSON, `name`,
/// `g` geohash and `bond` deposit. `content` stays empty:
/// the whole order lives in the tags.
///
/// The spec contradicts itself on `pm`: the text says
/// comma-separated methods and the example puts them as
/// extra tag elements; both shapes are accepted. Unknown
/// tags pass through: each platform adds its own.
library;


import 'evento.dart';
import 'limites.dart';

/// Kind de la orden P2P NIP-69.
/// The NIP-69 peer-to-peer order kind.
const kindOrdenP2p = 38383;

final _moneda = RegExp(r'^[A-Z]{3}$');
final _entero = RegExp(r'^(0|[1-9]\d*)$');
final _decimal = RegExp(r'^\d+(\.\d+)?$');
final _porcentaje = RegExp(r'^-?\d+(\.\d+)?$');
final _palabra = RegExp(r'^[a-z][a-z0-9-]*$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]{1,12}$');

const _estados = {'pending', 'canceled', 'in-progress', 'success', 'expired'};

/// null si no es una orden P2P o si está bien formada; motivo
/// de rechazo si no.
///
/// Returns null when [evento] is not a peer-to-peer order or
/// is well formed; otherwise the rejection reason.
String? motivoOrdenP2pInvalida(Evento evento) {
  if (evento.kind != kindOrdenP2p) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-69)';

  if (evento.content.isNotEmpty) {
    return invalido('orden P2P con content no vacío, '
        'la orden vive en los tags');
  }

  // Obligatorios de un solo valor: exactamente uno, sin
  // elementos de más y no vacío.
  final valores = <String, String>{};
  for (final nombre in [
    'd',
    'k',
    'f',
    's',
    'amt',
    'premium',
    'network',
    'layer',
    'expires_at',
    'expiration',
    'y',
    'z',
  ]) {
    final encontrados = tags(nombre);
    if (encontrados.length != 1 ||
        encontrados.single.length != 2 ||
        encontrados.single[1].trim().isEmpty) {
      return invalido('orden P2P exige exactamente un tag '
          '$nombre no vacío');
    }
    valores[nombre] = encontrados.single[1];
  }

  if (valores['k'] != 'sell' && valores['k'] != 'buy') {
    return invalido('tag k de orden P2P debe ser sell o buy');
  }
  if (!_moneda.hasMatch(valores['f']!)) {
    return invalido('tag f de orden P2P debe ser moneda '
        'ISO 4217 de 3 letras mayúsculas');
  }
  if (!_estados.contains(valores['s'])) {
    return invalido('tag s de orden P2P debe ser pending, '
        'canceled, in-progress, success o expired');
  }
  if (!_entero.hasMatch(valores['amt']!)) {
    return invalido('tag amt de orden P2P debe ser satoshis '
        'enteros (0 = cotizar al aceptar)');
  }
  if (!_porcentaje.hasMatch(valores['premium']!)) {
    return invalido('tag premium de orden P2P debe ser un '
        'porcentaje numérico');
  }
  for (final nombre in ['network', 'layer']) {
    if (!_palabra.hasMatch(valores[nombre]!)) {
      return invalido('tag $nombre de orden P2P debe ser una '
          'palabra en minúscula');
    }
  }
  if (valores['z'] != 'order') {
    return invalido('tag z de orden P2P debe ser order');
  }

  // fa: un monto fiat o el rango mínimo/máximo, positivos.
  final fas = tags('fa');
  if (fas.length != 1 || fas.single.length < 2 || fas.single.length > 3) {
    return invalido('orden P2P exige un tag fa con un monto '
        'o el rango mínimo/máximo');
  }
  final montos = [for (final v in fas.single.skip(1)) double.tryParse(v)];
  if (montos.any((m) => m == null || m <= 0) ||
      !fas.single.skip(1).every(_decimal.hasMatch)) {
    return invalido('tag fa de orden P2P con monto fiat no '
        'positivo');
  }
  if (montos.length == 2 && montos[0]! > montos[1]!) {
    return invalido('rango fa de orden P2P con mínimo mayor '
        'que el máximo');
  }

  // pm: elementos extra (ejemplo de la spec) o un solo valor
  // separado por comas (texto de la spec); sin repetir método.
  final pms = tags('pm');
  if (pms.length != 1 || pms.single.length < 2) {
    return invalido('orden P2P exige un tag pm con el método '
        'de pago');
  }
  final metodos = <String>[
    for (final v in pms.single.skip(1)) ...v.split(',').map((m) => m.trim()),
  ];
  if (metodos.any((m) => m.isEmpty)) {
    return invalido('tag pm de orden P2P con método de pago '
        'vacío');
  }
  if (metodos.map((m) => m.toLowerCase()).toSet().length != metodos.length) {
    return invalido('tag pm de orden P2P con método de pago '
        'repetido');
  }

  // expires_at deja de estar pending; expiration (NIP-40) es
  // cuándo el relay la borra: no puede borrarla antes de que
  // venza el pending. Que expiration ya haya pasado lo
  // rechaza NIP-40 después, con su mensaje.
  final vencePending = int.tryParse(valores['expires_at']!);
  final venceRelay = int.tryParse(valores['expiration']!);
  if (vencePending == null ||
      venceRelay == null ||
      !_entero.hasMatch(valores['expires_at']!) ||
      !_entero.hasMatch(valores['expiration']!)) {
    return invalido('expires_at/expiration de orden P2P deben '
        'ser timestamps unix en segundos');
  }
  if (venceRelay < vencePending) {
    return invalido('expiration de orden P2P anterior a '
        'expires_at');
  }

  // Opcionales: a lo sumo uno y con su forma si vienen.
  for (final nombre in ['source', 'rating', 'name', 'g', 'bond']) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1) {
      return invalido('tag $nombre duplicado en orden P2P');
    }
    if (encontrados.isEmpty) continue;
    final tag = encontrados.single;
    if (tag.length != 2 || tag[1].trim().isEmpty) {
      return invalido('tag $nombre vacío o con elementos de '
          'más en orden P2P');
    }
    switch (nombre) {
      case 'source':
        final uri = Uri.tryParse(tag[1]);
        if (uri == null ||
            (uri.scheme != 'http' && uri.scheme != 'https') ||
            uri.host.isEmpty) {
          return invalido('source de orden P2P debe ser URL '
              'http(s)');
        }
      case 'rating':
        Object? rating;
        try {
          rating = jsonDecodeAcotado(tag[1]);
        } catch (_) {
          rating = null;
        }
        if (rating is! Map || rating.values.any((v) => v is! num || v < 0)) {
          return invalido('rating de orden P2P debe ser un '
              'objeto JSON de números no negativos');
        }
      case 'g':
        if (!_geohash.hasMatch(tag[1])) {
          return invalido('tag g de orden P2P debe ser un '
              'geohash');
        }
      case 'bond':
        if (!_entero.hasMatch(tag[1])) {
          return invalido('bond de orden P2P debe ser satoshis '
              'enteros');
        }
    }
  }
  return null;
}
