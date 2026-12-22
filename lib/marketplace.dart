/// NIP-15 marketplace, relay side: stall 30017, product
/// 30018, marketplace UI 30019, auction product 30020,
/// bid 1021 and bid confirmation 1022. The addressable
/// kinds replace by author+kind+`d` and are filtered by
/// `#d`/`#t` through NIP-01/SQLite; here only the shape
/// is validated.
///
/// The `d` of 30017/30018/30020 MUST be the `id` in the
/// JSON `content` (spec): without that, editing the
/// stall/product would create a different one and the
/// client could not tie the order to it. Checkout goes
/// encrypted in kind 4 (NIP-04): the relay can neither
/// read nor validate it, and whether the chosen shipping
/// zone exists in the stall, whether an auction is edited
/// after the first bid, and whether the 1022 confirmation
/// is signed by the merchant are client/merchant rules,
/// since they are the ones who know the stall and the
/// bids. Unknown fields and tags pass through (each
/// marketplace's extensions). The spec marks NIP-15
/// `unrecommended` (it suggests NIP-99, already
/// supported); it is still validated so whatever arrives
/// with these kinds stays readable by the clients that
/// use it.
library;

import 'event.dart';
import 'hex.dart';
import 'limits.dart';

/// Kinds of NIP-15 handled here: stall 30017, product
/// 30018, marketplace UI 30019, auction product 30020,
/// bid 1021 and bid confirmation 1022.
const kindsMarketplace = {30017, 30018, 30019, 30020, 1021, 1022};

String _invalid(String detail) => 'invalid: $detail (NIP-15)';

bool _isNonEmptyText(Object? v) => v is String && v.trim().isNotEmpty;

bool _isAmount(Object? v) => v is num && v.isFinite && v >= 0;

bool _isWebUrl(Object? v) {
  if (v is! String) return false;
  final uri = Uri.tryParse(v);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

/// Shipping zones: in the stall with name/regions, in the
/// product/auction only id plus extra cost. [complete]
/// requires the stall form.
String? _zones(Object? v, {required bool complete}) {
  if (v is! List) return _invalid('shipping de mercado no es lista');
  if (complete && v.isEmpty) {
    return _invalid(
      'puesto sin zonas de envío: el cliente '
      'debe poder elegir exactamente una',
    );
  }
  final ids = <String>{};
  for (final zone in v) {
    if (zone is! Map) {
      return _invalid('zona de envío de mercado no es objeto');
    }
    if (!_isNonEmptyText(zone['id']) || !ids.add(zone['id'] as String)) {
      return _invalid('zona de envío sin id o con id repetido');
    }
    if (!_isAmount(zone['cost'])) {
      return _invalid(
        'costo de envío de mercado no es '
        'número >= 0',
      );
    }
    if (zone['name'] != null && zone['name'] is! String) {
      return _invalid('nombre de zona de envío no es string');
    }
    if (complete) {
      final regions = zone['regions'];
      if (regions is! List ||
          regions.isEmpty ||
          regions.any((r) => !_isNonEmptyText(r))) {
        return _invalid(
          'zona de envío sin regions '
          '(lista de strings no vacíos)',
        );
      }
    }
  }
  return null;
}

String? _images(Object? v) {
  if (v == null) return null;
  if (v is! List) return _invalid('images de mercado no es lista');
  final urls = <String>{};
  for (final url in v) {
    if (!_isWebUrl(url) || !urls.add(url as String)) {
      return _invalid(
        'images de mercado con URL no http(s) '
        'o repetida',
      );
    }
  }
  return null;
}

String? _specs(Object? v) {
  if (v == null) return null;
  if (v is! List) return _invalid('specs de mercado no es lista');
  for (final pair in v) {
    if (pair is! List ||
        pair.length != 2 ||
        !_isNonEmptyText(pair[0]) ||
        pair[1] is! String) {
      return _invalid(
        'specs de mercado debe ser lista de '
        'pares [clave, valor] string',
      );
    }
  }
  return null;
}

/// JSON object `content` plus a single `d` equal to the
/// JSON `id`, for 30017/30018/30020. Returns the object
/// or the rejection reason.
({Map<String, dynamic>? data, String? reason}) _withId(
  Event event,
  String what,
) {
  final ds = _tags(event, 'd');
  if (ds.length != 1 ||
      ds.single.length != 2 ||
      !_isNonEmptyText(ds.single[1])) {
    return (
      data: null,
      reason: _invalid('$what exige exactamente un tag d no vacío'),
    );
  }
  Object? data;
  try {
    data = boundedJsonDecode(event.content);
  } catch (_) {
    return (data: null, reason: _invalid('$what: content no es JSON'));
  }
  if (data is! Map<String, dynamic>) {
    return (
      data: null,
      reason: _invalid('$what: content debe ser objeto JSON'),
    );
  }
  if (data['id'] != ds.single[1]) {
    return (
      data: null,
      reason: _invalid('$what: el tag d debe ser el id del content'),
    );
  }
  return (data: data, reason: null);
}

String? _stall(Event event) {
  final (:data, :reason) = _withId(event, 'puesto 30017');
  if (reason != null) return reason;
  final d = data!;
  if (!_isNonEmptyText(d['name'])) {
    return _invalid('puesto sin name');
  }
  if (d['description'] != null && d['description'] is! String) {
    return _invalid('description de puesto no es string');
  }
  if (!_isNonEmptyText(d['currency'])) {
    return _invalid('puesto sin currency');
  }
  return _zones(d['shipping'], complete: true);
}

/// Fields shared by product 30018 and auction 30020.
String? _productBase(Map<String, dynamic> d, String what) {
  if (!_isNonEmptyText(d['stall_id'])) {
    return _invalid('$what sin stall_id');
  }
  if (!_isNonEmptyText(d['name'])) return _invalid('$what sin name');
  if (d['description'] != null && d['description'] is! String) {
    return _invalid('description de $what no es string');
  }
  return _images(d['images']) ??
      _specs(d['specs']) ??
      (d['shipping'] == null ? null : _zones(d['shipping'], complete: false));
}

String? _product(Event event) {
  final (:data, :reason) = _withId(event, 'producto 30018');
  if (reason != null) return reason;
  final d = data!;
  final base = _productBase(d, 'producto');
  if (base != null) return base;
  if (!_isNonEmptyText(d['currency'])) {
    return _invalid('producto sin currency');
  }
  if (!_isAmount(d['price'])) {
    return _invalid('price de producto no es número >= 0');
  }
  // quantity: int >= 0, or null = unlimited (digital/service).
  if (d.containsKey('quantity') &&
      d['quantity'] != null &&
      (d['quantity'] is! int || (d['quantity'] as int) < 0)) {
    return _invalid(
      'quantity de producto debe ser int >= 0 '
      'o null',
    );
  }
  // t categories: NIP-24 requires the lowercase hashtag form;
  // here only that the same category is not repeated.
  final categories = <String>{};
  for (final t in _tags(event, 't')) {
    if (t.length >= 2 && !categories.add(t[1])) {
      return _invalid('categoría t repetida en producto');
    }
  }
  return null;
}

String? _auction(Event event) {
  final (:data, :reason) = _withId(event, 'subasta 30020');
  if (reason != null) return reason;
  final d = data!;
  final base = _productBase(d, 'subasta');
  if (base != null) return base;
  if (d['starting_bid'] is! int || (d['starting_bid'] as int) < 0) {
    return _invalid('starting_bid de subasta debe ser int >= 0');
  }
  if (d['start_date'] != null &&
      (d['start_date'] is! int || (d['start_date'] as int) < 0)) {
    return _invalid('start_date de subasta no es timestamp unix');
  }
  if (d['duration'] != null &&
      (d['duration'] is! int || (d['duration'] as int) <= 0)) {
    return _invalid(
      'duration de subasta debe ser int > 0 '
      '(segundos)',
    );
  }
  return null;
}

String? _marketplaceUi(Event event) {
  // The spec defines no tags for 30019; if it carries a d (it is
  // addressable), just one and non-empty.
  final ds = _tags(event, 'd');
  if (ds.length > 1 ||
      (ds.isNotEmpty &&
          (ds.single.length != 2 || !_isNonEmptyText(ds.single[1])))) {
    return _invalid('vidriera 30019 con tag d duplicado o vacío');
  }
  Object? data;
  try {
    data = boundedJsonDecode(event.content);
  } catch (_) {
    return _invalid('vidriera 30019: content no es JSON');
  }
  if (data is! Map<String, dynamic>) {
    return _invalid('vidriera 30019: content debe ser objeto JSON');
  }
  for (final field in ['name', 'about']) {
    if (data[field] != null && data[field] is! String) {
      return _invalid('$field de vidriera no es string');
    }
  }
  final ui = data['ui'];
  if (ui != null) {
    if (ui is! Map) return _invalid('ui de vidriera no es objeto');
    for (final field in ['picture', 'banner']) {
      if (ui[field] != null && !_isWebUrl(ui[field])) {
        return _invalid('ui.$field de vidriera no es URL http(s)');
      }
    }
    if (ui['theme'] != null && ui['theme'] is! String) {
      return _invalid('ui.theme de vidriera no es string');
    }
    if (ui['darkMode'] != null && ui['darkMode'] is! bool) {
      return _invalid('ui.darkMode de vidriera no es bool');
    }
  }
  final merchants = data['merchants'];
  if (merchants != null) {
    if (merchants is! List) {
      return _invalid('merchants de vidriera no es lista');
    }
    final seen = <String>{};
    for (final pk in merchants) {
      if (pk is! String || !isLowercaseHex(pk, 64) || !seen.add(pk)) {
        return _invalid(
          'merchants de vidriera debe ser lista '
          'de pubkeys hex64 sin repetir',
        );
      }
    }
  }
  return null;
}

String? _bid(Event event) {
  final es = _tags(event, 'e');
  if (es.length != 1 ||
      es.single.length < 2 ||
      !isLowercaseHex(es.single[1], 64)) {
    return _invalid(
      'oferta 1021 exige un solo tag e con el '
      'id hex64 de la subasta',
    );
  }
  // content: amount in sats, a positive integer in decimal.
  final amount = int.tryParse(event.content);
  if (amount == null || amount <= 0 || event.content != '$amount') {
    return _invalid(
      'oferta 1021: content debe ser el monto '
      'en sats, entero positivo',
    );
  }
  return null;
}

String? _confirmation(Event event) {
  final es = _tags(event, 'e');
  if (es.length != 2 ||
      es.any((t) => t.length < 2 || !isLowercaseHex(t[1], 64)) ||
      es[0][1] == es[1][1]) {
    return _invalid(
      'confirmación 1022 exige dos tags e '
      'hex64 distintos: oferta y subasta',
    );
  }
  Object? data;
  try {
    data = boundedJsonDecode(event.content);
  } catch (_) {
    return _invalid('confirmación 1022: content no es JSON');
  }
  if (data is! Map<String, dynamic>) {
    return _invalid(
      'confirmación 1022: content debe ser '
      'objeto JSON',
    );
  }
  const statuses = {'accepted', 'rejected', 'pending', 'winner'};
  if (!statuses.contains(data['status'])) {
    return _invalid(
      'status de confirmación 1022 debe ser '
      'accepted/rejected/pending/winner',
    );
  }
  if (data['message'] != null && data['message'] is! String) {
    return _invalid('message de confirmación 1022 no es string');
  }
  if (data['duration_extended'] != null &&
      (data['duration_extended'] is! int ||
          (data['duration_extended'] as int) < 0)) {
    return _invalid(
      'duration_extended de confirmación 1022 '
      'debe ser int >= 0',
    );
  }
  return null;
}

/// Returns null when [event] is not a marketplace kind
/// (see [kindsMarketplace]) or is well formed; otherwise a
/// human-readable `invalid: ...` reason (NIP-15). In
/// short: a stall 30017 needs `name`, `currency` and at
/// least one complete shipping zone; a product 30018
/// needs `stall_id`, `name`, `currency`, a non-negative
/// `price` and no repeated `t` category; the UI 30019
/// carries optional `name`/`about`/`ui`/`merchants`
/// (hex64 pubkeys, no repeats); an auction 30020 needs
/// an integer `starting_bid`; a bid 1021 points with one
/// `e` tag at the auction and its `content` is the
/// amount in sats, a positive integer; a confirmation
/// 1022 has two distinct `e` tags (bid and auction) and
/// a `status` of accepted/rejected/pending/winner. For
/// 30017/30018/30020 the single `d` tag must equal the
/// `id` inside the JSON `content`.
String? invalidMarketplaceReason(Event event) {
  return switch (event.kind) {
    30017 => _stall(event),
    30018 => _product(event),
    30019 => _marketplaceUi(event),
    30020 => _auction(event),
    1021 => _bid(event),
    1022 => _confirmation(event),
    _ => null,
  };
}
