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

import 'event.dart';
import 'limits.dart';

/// The NIP-69 peer-to-peer order kind.
const kindP2pOrder = 38383;

final _currency = RegExp(r'^[A-Z]{3}$');
final _integer = RegExp(r'^(0|[1-9]\d*)$');
final _decimal = RegExp(r'^\d+(\.\d+)?$');
final _percentage = RegExp(r'^-?\d+(\.\d+)?$');
final _word = RegExp(r'^[a-z][a-z0-9-]*$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]{1,12}$');

const _statuses = {'pending', 'canceled', 'in-progress', 'success', 'expired'};

/// Returns null when [event] is not a peer-to-peer order or
/// is well formed; otherwise the rejection reason.
String? invalidP2pOrderReason(Event event) {
  if (event.kind != kindP2pOrder) return null;
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-69)';

  if (event.content.isNotEmpty) {
    return invalid(
      'orden P2P con content no vacío, '
      'la orden vive en los tags',
    );
  }

  final values = <String, String>{};
  for (final name in [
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
    final found = tags(name);
    if (found.length != 1 ||
        found.single.length != 2 ||
        found.single[1].trim().isEmpty) {
      return invalid(
        'orden P2P exige exactamente un tag '
        '$name no vacío',
      );
    }
    values[name] = found.single[1];
  }

  if (values['k'] != 'sell' && values['k'] != 'buy') {
    return invalid('tag k de orden P2P debe ser sell o buy');
  }
  if (!_currency.hasMatch(values['f']!)) {
    return invalid(
      'tag f de orden P2P debe ser moneda '
      'ISO 4217 de 3 letras mayúsculas',
    );
  }
  if (!_statuses.contains(values['s'])) {
    return invalid(
      'tag s de orden P2P debe ser pending, '
      'canceled, in-progress, success o expired',
    );
  }
  if (!_integer.hasMatch(values['amt']!)) {
    return invalid(
      'tag amt de orden P2P debe ser satoshis '
      'enteros (0 = cotizar al aceptar)',
    );
  }
  if (!_percentage.hasMatch(values['premium']!)) {
    return invalid(
      'tag premium de orden P2P debe ser un '
      'porcentaje numérico',
    );
  }
  for (final name in ['network', 'layer']) {
    if (!_word.hasMatch(values[name]!)) {
      return invalid(
        'tag $name de orden P2P debe ser una '
        'palabra en minúscula',
      );
    }
  }
  if (values['z'] != 'order') {
    return invalid('tag z de orden P2P debe ser order');
  }

  final fas = tags('fa');
  if (fas.length != 1 || fas.single.length < 2 || fas.single.length > 3) {
    return invalid(
      'orden P2P exige un tag fa con un monto '
      'o el rango mínimo/máximo',
    );
  }
  final amounts = [for (final v in fas.single.skip(1)) double.tryParse(v)];
  if (amounts.any((m) => m == null || m <= 0) ||
      !fas.single.skip(1).every(_decimal.hasMatch)) {
    return invalid(
      'tag fa de orden P2P con monto fiat no '
      'positivo',
    );
  }
  if (amounts.length == 2 && amounts[0]! > amounts[1]!) {
    return invalid(
      'rango fa de orden P2P con mínimo mayor '
      'que el máximo',
    );
  }

  final pms = tags('pm');
  if (pms.length != 1 || pms.single.length < 2) {
    return invalid(
      'orden P2P exige un tag pm con el método '
      'de pago',
    );
  }
  final methods = <String>[
    for (final v in pms.single.skip(1)) ...v.split(',').map((m) => m.trim()),
  ];
  if (methods.any((m) => m.isEmpty)) {
    return invalid(
      'tag pm de orden P2P con método de pago '
      'vacío',
    );
  }
  if (methods.map((m) => m.toLowerCase()).toSet().length != methods.length) {
    return invalid(
      'tag pm de orden P2P con método de pago '
      'repetido',
    );
  }

  final pendingExpiry = int.tryParse(values['expires_at']!);
  final relayExpiry = int.tryParse(values['expiration']!);
  if (pendingExpiry == null ||
      relayExpiry == null ||
      !_integer.hasMatch(values['expires_at']!) ||
      !_integer.hasMatch(values['expiration']!)) {
    return invalid(
      'expires_at/expiration de orden P2P deben '
      'ser timestamps unix en segundos',
    );
  }
  if (relayExpiry < pendingExpiry) {
    return invalid(
      'expiration de orden P2P anterior a '
      'expires_at',
    );
  }

  for (final name in ['source', 'rating', 'name', 'g', 'bond']) {
    final found = tags(name);
    if (found.length > 1) {
      return invalid('tag $name duplicado en orden P2P');
    }
    if (found.isEmpty) continue;
    final tag = found.single;
    if (tag.length != 2 || tag[1].trim().isEmpty) {
      return invalid(
        'tag $name vacío o con elementos de '
        'más en orden P2P',
      );
    }
    switch (name) {
      case 'source':
        final uri = Uri.tryParse(tag[1]);
        if (uri == null ||
            (uri.scheme != 'http' && uri.scheme != 'https') ||
            uri.host.isEmpty) {
          return invalid(
            'source de orden P2P debe ser URL '
            'http(s)',
          );
        }
      case 'rating':
        Object? rating;
        try {
          rating = boundedJsonDecode(tag[1]);
        } catch (_) {
          rating = null;
        }
        if (rating is! Map || rating.values.any((v) => v is! num || v < 0)) {
          return invalid(
            'rating de orden P2P debe ser un '
            'objeto JSON de números no negativos',
          );
        }
      case 'g':
        if (!_geohash.hasMatch(tag[1])) {
          return invalid(
            'tag g de orden P2P debe ser un '
            'geohash',
          );
        }
      case 'bond':
        if (!_integer.hasMatch(tag[1])) {
          return invalid(
            'bond de orden P2P debe ser satoshis '
            'enteros',
          );
        }
    }
  }
  return null;
}
