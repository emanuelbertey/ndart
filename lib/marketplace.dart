/// NIP-15 mercado, parte relay: puesto 30017, producto
/// 30018, vidriera 30019, producto en subasta 30020, oferta
/// 1021 y confirmación de oferta 1022. Los direccionables
/// reemplazan por autor+kind+`d` y se filtran por `#d`/`#t`
/// con NIP-01/SQLite; acá solo se valida la forma.
///
/// El `d` de 30017/30018/30020 MUST ser el `id` del JSON de
/// `content` (spec): sin eso, editar el puesto/producto
/// crearía otro y el cliente no podría atar la orden. El
/// checkout va cifrado en kind 4 (NIP-04): el relay no lo
/// puede leer ni validar, y que la zona de envío elegida
/// exista en el puesto, que la subasta no se edite tras la
/// primera oferta y que la confirmación 1022 la firme el
/// comerciante son reglas del cliente/comerciante, que es
/// quien conoce el puesto y las ofertas. Campos y tags
/// desconocidos pasan (extensiones de cada mercado).
/// La spec marca NIP-15 `unrecommended` (sugiere NIP-99,
/// ya soportado); igual se valida para que lo que entre
/// con estos kinds sea legible por los clientes que lo usan.
///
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


import 'evento.dart';
import 'hex.dart';
import 'limites.dart';

/// Kinds of NIP-15 handled here: stall 30017, product
/// 30018, marketplace UI 30019, auction product 30020,
/// bid 1021 and bid confirmation 1022.
const kindsMarketplace = {30017, 30018, 30019, 30020, 1021, 1022};

String _invalido(String detalle) => 'invalid: $detalle (NIP-15)';

bool _texto(Object? v) => v is String && v.trim().isNotEmpty;

bool _monto(Object? v) => v is num && v.isFinite && v >= 0;

bool _urlWeb(Object? v) {
  if (v is! String) return false;
  final uri = Uri.tryParse(v);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

List<List<String>> _tags(Evento evento, String nombre) => [
      for (final t in evento.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Zonas de envío: en el puesto con nombre/regiones, en el
/// producto/subasta solo id + costo extra. [completas] exige
/// la forma del puesto.
///
/// Shipping zones: in the stall with name/regions, in the
/// product/auction only id plus extra cost. [completas]
/// requires the stall form.
String? _zonas(Object? v, {required bool completas}) {
  if (v is! List) return _invalido('shipping de mercado no es lista');
  if (completas && v.isEmpty) {
    return _invalido('puesto sin zonas de envío: el cliente '
        'debe poder elegir exactamente una');
  }
  final ids = <String>{};
  for (final zona in v) {
    if (zona is! Map) {
      return _invalido('zona de envío de mercado no es objeto');
    }
    if (!_texto(zona['id']) || !ids.add(zona['id'] as String)) {
      return _invalido('zona de envío sin id o con id repetido');
    }
    if (!_monto(zona['cost'])) {
      return _invalido('costo de envío de mercado no es '
          'número >= 0');
    }
    if (zona['name'] != null && zona['name'] is! String) {
      return _invalido('nombre de zona de envío no es string');
    }
    if (completas) {
      final regiones = zona['regions'];
      if (regiones is! List ||
          regiones.isEmpty ||
          regiones.any((r) => !_texto(r))) {
        return _invalido('zona de envío sin regions '
            '(lista de strings no vacíos)');
      }
    }
  }
  return null;
}

String? _imagenes(Object? v) {
  if (v == null) return null;
  if (v is! List) return _invalido('images de mercado no es lista');
  final urls = <String>{};
  for (final url in v) {
    if (!_urlWeb(url) || !urls.add(url as String)) {
      return _invalido('images de mercado con URL no http(s) '
          'o repetida');
    }
  }
  return null;
}

String? _specs(Object? v) {
  if (v == null) return null;
  if (v is! List) return _invalido('specs de mercado no es lista');
  for (final par in v) {
    if (par is! List ||
        par.length != 2 ||
        !_texto(par[0]) ||
        par[1] is! String) {
      return _invalido('specs de mercado debe ser lista de '
          'pares [clave, valor] string');
    }
  }
  return null;
}

/// Content JSON objeto + `d` único igual al `id` del JSON,
/// para 30017/30018/30020. Devuelve el objeto o el motivo.
///
/// JSON object `content` plus a single `d` equal to the
/// JSON `id`, for 30017/30018/30020. Returns the object
/// or the rejection reason.
({Map<String, dynamic>? datos, String? motivo}) _conId(
    Evento evento, String que) {
  final ds = _tags(evento, 'd');
  if (ds.length != 1 || ds.single.length != 2 || !_texto(ds.single[1])) {
    return (
      datos: null,
      motivo: _invalido('$que exige exactamente un tag d no vacío')
    );
  }
  Object? datos;
  try {
    datos = jsonDecodeAcotado(evento.content);
  } catch (_) {
    return (datos: null, motivo: _invalido('$que: content no es JSON'));
  }
  if (datos is! Map<String, dynamic>) {
    return (
      datos: null,
      motivo: _invalido('$que: content debe ser objeto JSON')
    );
  }
  if (datos['id'] != ds.single[1]) {
    return (
      datos: null,
      motivo: _invalido('$que: el tag d debe ser el id del content')
    );
  }
  return (datos: datos, motivo: null);
}

String? _puesto(Evento evento) {
  final (:datos, :motivo) = _conId(evento, 'puesto 30017');
  if (motivo != null) return motivo;
  final d = datos!;
  if (!_texto(d['name'])) {
    return _invalido('puesto sin name');
  }
  if (d['description'] != null && d['description'] is! String) {
    return _invalido('description de puesto no es string');
  }
  if (!_texto(d['currency'])) {
    return _invalido('puesto sin currency');
  }
  return _zonas(d['shipping'], completas: true);
}

/// Campos comunes de producto 30018 y subasta 30020.
///
/// Fields shared by product 30018 and auction 30020.
String? _productoBase(Map<String, dynamic> d, String que) {
  if (!_texto(d['stall_id'])) {
    return _invalido('$que sin stall_id');
  }
  if (!_texto(d['name'])) return _invalido('$que sin name');
  if (d['description'] != null && d['description'] is! String) {
    return _invalido('description de $que no es string');
  }
  return _imagenes(d['images']) ??
      _specs(d['specs']) ??
      (d['shipping'] == null ? null : _zonas(d['shipping'], completas: false));
}

String? _producto(Evento evento) {
  final (:datos, :motivo) = _conId(evento, 'producto 30018');
  if (motivo != null) return motivo;
  final d = datos!;
  final base = _productoBase(d, 'producto');
  if (base != null) return base;
  if (!_texto(d['currency'])) {
    return _invalido('producto sin currency');
  }
  if (!_monto(d['price'])) {
    return _invalido('price de producto no es número >= 0');
  }
  // quantity: int >= 0, o null = ilimitado (digital/servicio).
  if (d.containsKey('quantity') &&
      d['quantity'] != null &&
      (d['quantity'] is! int || (d['quantity'] as int) < 0)) {
    return _invalido('quantity de producto debe ser int >= 0 '
        'o null');
  }
  // Categorías t: la forma hashtag minúscula la exige NIP-24;
  // acá solo que no se repita la misma categoría.
  final categorias = <String>{};
  for (final t in _tags(evento, 't')) {
    if (t.length >= 2 && !categorias.add(t[1])) {
      return _invalido('categoría t repetida en producto');
    }
  }
  return null;
}

String? _subasta(Evento evento) {
  final (:datos, :motivo) = _conId(evento, 'subasta 30020');
  if (motivo != null) return motivo;
  final d = datos!;
  final base = _productoBase(d, 'subasta');
  if (base != null) return base;
  if (d['starting_bid'] is! int || (d['starting_bid'] as int) < 0) {
    return _invalido('starting_bid de subasta debe ser int >= 0');
  }
  if (d['start_date'] != null &&
      (d['start_date'] is! int || (d['start_date'] as int) < 0)) {
    return _invalido('start_date de subasta no es timestamp unix');
  }
  if (d['duration'] != null &&
      (d['duration'] is! int || (d['duration'] as int) <= 0)) {
    return _invalido('duration de subasta debe ser int > 0 '
        '(segundos)');
  }
  return null;
}

String? _vidriera(Evento evento) {
  // La spec no define tags para 30019; si trae d (es
  // direccionable), uno solo y no vacío.
  final ds = _tags(evento, 'd');
  if (ds.length > 1 ||
      (ds.isNotEmpty && (ds.single.length != 2 || !_texto(ds.single[1])))) {
    return _invalido('vidriera 30019 con tag d duplicado o vacío');
  }
  Object? datos;
  try {
    datos = jsonDecodeAcotado(evento.content);
  } catch (_) {
    return _invalido('vidriera 30019: content no es JSON');
  }
  if (datos is! Map<String, dynamic>) {
    return _invalido('vidriera 30019: content debe ser objeto JSON');
  }
  for (final campo in ['name', 'about']) {
    if (datos[campo] != null && datos[campo] is! String) {
      return _invalido('$campo de vidriera no es string');
    }
  }
  final ui = datos['ui'];
  if (ui != null) {
    if (ui is! Map) return _invalido('ui de vidriera no es objeto');
    for (final campo in ['picture', 'banner']) {
      if (ui[campo] != null && !_urlWeb(ui[campo])) {
        return _invalido('ui.$campo de vidriera no es URL http(s)');
      }
    }
    if (ui['theme'] != null && ui['theme'] is! String) {
      return _invalido('ui.theme de vidriera no es string');
    }
    if (ui['darkMode'] != null && ui['darkMode'] is! bool) {
      return _invalido('ui.darkMode de vidriera no es bool');
    }
  }
  final comerciantes = datos['merchants'];
  if (comerciantes != null) {
    if (comerciantes is! List) {
      return _invalido('merchants de vidriera no es lista');
    }
    final vistos = <String>{};
    for (final pk in comerciantes) {
      if (pk is! String || !esHexMinuscula(pk, 64) || !vistos.add(pk)) {
        return _invalido('merchants de vidriera debe ser lista '
            'de pubkeys hex64 sin repetir');
      }
    }
  }
  return null;
}

String? _oferta(Evento evento) {
  final es = _tags(evento, 'e');
  if (es.length != 1 ||
      es.single.length < 2 ||
      !esHexMinuscula(es.single[1], 64)) {
    return _invalido('oferta 1021 exige un solo tag e con el '
        'id hex64 de la subasta');
  }
  // content: monto en sats, entero positivo en decimal.
  final monto = int.tryParse(evento.content);
  if (monto == null || monto <= 0 || evento.content != '$monto') {
    return _invalido('oferta 1021: content debe ser el monto '
        'en sats, entero positivo');
  }
  return null;
}

String? _confirmacion(Evento evento) {
  final es = _tags(evento, 'e');
  if (es.length != 2 ||
      es.any((t) => t.length < 2 || !esHexMinuscula(t[1], 64)) ||
      es[0][1] == es[1][1]) {
    return _invalido('confirmación 1022 exige dos tags e '
        'hex64 distintos: oferta y subasta');
  }
  Object? datos;
  try {
    datos = jsonDecodeAcotado(evento.content);
  } catch (_) {
    return _invalido('confirmación 1022: content no es JSON');
  }
  if (datos is! Map<String, dynamic>) {
    return _invalido('confirmación 1022: content debe ser '
        'objeto JSON');
  }
  const estados = {'accepted', 'rejected', 'pending', 'winner'};
  if (!estados.contains(datos['status'])) {
    return _invalido('status de confirmación 1022 debe ser '
        'accepted/rejected/pending/winner');
  }
  if (datos['message'] != null && datos['message'] is! String) {
    return _invalido('message de confirmación 1022 no es string');
  }
  if (datos['duration_extended'] != null &&
      (datos['duration_extended'] is! int ||
          (datos['duration_extended'] as int) < 0)) {
    return _invalido('duration_extended de confirmación 1022 '
        'debe ser int >= 0');
  }
  return null;
}

/// null si no es de mercado o si está bien formado.
///
/// Returns null when [evento] is not a marketplace kind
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
String? invalidMarketplaceReason(Evento evento) {
  return switch (evento.kind) {
    30017 => _puesto(evento),
    30018 => _producto(evento),
    30019 => _vidriera(evento),
    30020 => _subasta(evento),
    1021 => _oferta(evento),
    1022 => _confirmacion(evento),
    _ => null,
  };
}
