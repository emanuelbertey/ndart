/// NIP-99 clasificados, parte relay: kind 30402 direccionable
/// (producto/servicio/oferta, descripción Markdown en
/// `content`, identidad editable en el tag `d`) y kind 30403
/// borrador/inactivo con la misma estructura. El reemplazo por
/// autor+kind+`d` y los filtros `#d`/`#t`/`#g` ya los
/// resuelven NIP-01/SQLite; acá solo se valida la forma.
///
/// La spec marca title/summary/published_at/location/price/
/// status como SHOULD: en el clasificado publicado (30402) se
/// exige `title` y descripción —sin eso no hay aviso que
/// mostrar— y el borrador (30403) puede ir incompleto. Lo
/// opcional conocido, si viene, va con su forma: `price`
/// único `["price", "&lt;número>", "&lt;moneda 3 letras>",
/// "&lt;frecuencia?>"]`, `status` active/sold, `published_at`
/// unix no posterior al evento, `image` http(s) con dimensión
/// `WxH` opcional sin repetir URL, `g` geohash sin repetir y
/// referencias `e`/`a` del ejemplo de la spec con hint ws(s)
/// opcional. `t` lo valida NIP-24. Tags desconocidos pasan:
/// la extensión de e-commerce y cada cliente agregan los
/// suyos sin que el relay los entienda.
///
/// NIP-99 classified listings, relay side: kind 30402 is an
/// addressable listing (product, service, or offer, with a
/// Markdown description in `content` and its editable
/// identity in the `d` tag), and kind 30403 is a draft or
/// inactive listing with the same shape. Replacement by
/// author+kind+`d` and the `#d`/`#t`/`#g` filters are
/// already handled by NIP-01/SQLite; this file only
/// validates the shape.
///
/// The spec marks title/summary/published_at/location/
/// price/status as SHOULD: a published listing (30402)
/// must carry a `title` and a description — without them
/// there is no listing to show — while a draft (30403) may
/// be incomplete. Known optional tags, when present, must
/// keep their shape: a single `price` tag
/// `["price", "&lt;number&gt;", "&lt;3-letter currency&gt;",
/// "&lt;frequency?&gt;"]`, `status` active/sold,
/// `published_at` a unix timestamp not later than the
/// event, `image` http(s) URLs with an optional `WxH`
/// dimension and no repeated URL, `g` geohashes without
/// repeats, and the `e`/`a` references from the spec
/// example with an optional ws(s) hint. `t` is validated
/// by NIP-24. Unknown tags pass through: e-commerce
/// extensions and each client add their own without the
/// relay needing to understand them.
library;

import 'evento.dart';

/// Kind of a published NIP-99 classified listing.
const kindClasificado = 30402;

/// Kind of a draft or inactive NIP-99 classified listing.
const kindBorradorClasificado = 30403;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _numero = RegExp(r'^\d+(\.\d+)?$');
final _moneda = RegExp(r'^[A-Za-z]{3}$');
final _frecuencia = RegExp(r'^[A-Za-z][A-Za-z-]*$');
final _dimension = RegExp(r'^\d+x\d+$');
final _coordenada = RegExp(r'^\d+:[0-9a-f]{64}:.*$', dotAll: true);

bool _urlValida(String valor, Set<String> esquemas) {
  final uri = Uri.tryParse(valor);
  return uri != null && esquemas.contains(uri.scheme) && uri.host.isNotEmpty;
}

/// null si no es clasificado o si está bien formado; motivo
/// de rechazo si no.
///
/// Returns null when [evento] is not a classified listing
/// or is well formed; otherwise returns the rejection
/// reason. A published listing (kind 30402) needs a
/// non-blank description in `content` and a `title` tag; a
/// draft (kind 30403) may omit both. Both kinds need
/// exactly one non-empty `d` tag, and every known optional
/// tag present (`summary`, `location`, `published_at`,
/// `price`, `status`, `image`, `g`, `e`, `a`) must keep
/// the shape described in the library documentation.
String? motivoClasificadoInvalido(Evento evento) {
  if (evento.kind != kindClasificado &&
      evento.kind != kindBorradorClasificado) {
    return null;
  }
  final publicado = evento.kind == kindClasificado;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];
  String invalido(String detalle) => 'invalid: $detalle (NIP-99)';

  if (publicado && evento.content.trim().isEmpty) {
    return invalido('clasificado sin descripción en content');
  }
  // La editabilidad vive en el `d`: sin él, cada versión sería
  // un aviso distinto y no habría reemplazo ni sold que pise.
  // Editability lives in the `d` tag: without it, each
  // version would be a different listing and there would be
  // no replacement, nor a sold version overwriting it.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
    return invalido('clasificado exige exactamente un tag d no vacío');
  }

  for (final nombre in ['title', 'summary', 'location']) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1) {
      return invalido('tag $nombre duplicado en clasificado');
    }
    if (encontrados.isEmpty) {
      if (nombre == 'title' && publicado) {
        return invalido('clasificado exige tag title');
      }
      continue;
    }
    final tag = encontrados.single;
    if (tag.length != 2 || tag[1].trim().isEmpty) {
      return invalido('tag $nombre vacío o con elementos de más '
          'en clasificado');
    }
  }

  final publicadosEn = tags('published_at');
  if (publicadosEn.length > 1) {
    return invalido('tag published_at duplicado en clasificado');
  }
  if (publicadosEn.isNotEmpty) {
    final tag = publicadosEn.single;
    final valor = tag.length == 2 ? int.tryParse(tag[1]) : null;
    if (valor == null || valor < 0 || tag[1] != '$valor') {
      return invalido('published_at de clasificado no es '
          'timestamp unix en segundos');
    }
    if (valor > evento.createdAt) {
      return invalido('published_at de clasificado posterior '
          'al created_at del evento');
    }
  }

  final precios = tags('price');
  if (precios.length > 1) {
    return invalido('tag price duplicado en clasificado');
  }
  if (precios.isNotEmpty) {
    final tag = precios.single;
    if (tag.length < 3 || tag.length > 4) {
      return invalido('price de clasificado debe ser '
          '["price", "<número>", "<moneda>", "<frecuencia?>"]');
    }
    if (!_numero.hasMatch(tag[1])) {
      return invalido('price de clasificado con monto no numérico: '
          '${tag[1]}');
    }
    if (!_moneda.hasMatch(tag[2])) {
      return invalido('price de clasificado con moneda que no es '
          'código de 3 letras: ${tag[2]}');
    }
    if (tag.length == 4 && !_frecuencia.hasMatch(tag[3])) {
      return invalido('price de clasificado con frecuencia que no '
          'es una palabra: ${tag[3]}');
    }
  }

  final estados = tags('status');
  if (estados.length > 1) {
    return invalido('tag status duplicado en clasificado');
  }
  if (estados.isNotEmpty &&
      (estados.single.length != 2 ||
          (estados.single[1] != 'active' && estados.single[1] != 'sold'))) {
    return invalido('status de clasificado debe ser active o sold');
  }

  final urlsImagen = <String>{};
  for (final tag in tags('image')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_urlValida(tag[1], {'http', 'https'})) {
      return invalido('image de clasificado debe ser URL http(s) '
          'con dimensión opcional');
    }
    if (tag.length == 3 && !_dimension.hasMatch(tag[2])) {
      return invalido('image de clasificado con dimensión que no '
          'es WxH: ${tag[2]}');
    }
    if (!urlsImagen.add(tag[1])) {
      return invalido('image repetida en clasificado');
    }
  }

  final geohashes = <String>{};
  for (final tag in tags('g')) {
    if (tag.length != 2 || !_geohash.hasMatch(tag[1])) {
      return invalido('tag g de clasificado debe ser un geohash');
    }
    if (!geohashes.add(tag[1])) {
      return invalido('tag g repetido en clasificado');
    }
  }

  // Referencias del ejemplo de la spec: `e` a un evento y `a`
  // a un direccionable, con relay hint ws(s) opcional.
  // References from the spec example: `e` to an event and
  // `a` to an addressable event, with an optional ws(s)
  // relay hint.
  final referencias = <String>{};
  for (final tag in tags('e')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length == 3 && !_urlValida(tag[2], {'ws', 'wss'}))) {
      return invalido('referencia e de clasificado debe ser id '
          'hex64 con relay hint ws(s) opcional');
    }
    if (!referencias.add('e:${tag[1]}')) {
      return invalido('referencia e repetida en clasificado');
    }
  }
  for (final tag in tags('a')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_coordenada.hasMatch(tag[1]) ||
        (tag.length == 3 && !_urlValida(tag[2], {'ws', 'wss'}))) {
      return invalido('referencia a de clasificado debe ser '
          'coordenada kind:pubkey:d con relay hint ws(s) opcional');
    }
    if (!referencias.add('a:${tag[1]}')) {
      return invalido('referencia a repetida en clasificado');
    }
  }
  return null;
}
