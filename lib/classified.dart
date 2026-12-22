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

import 'event.dart';

/// Kind of a published NIP-99 classified listing.
const kindClassified = 30402;

/// Kind of a draft or inactive NIP-99 classified listing.
const kindDraftClassified = 30403;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _number = RegExp(r'^\d+(\.\d+)?$');
final _currency = RegExp(r'^[A-Za-z]{3}$');
final _frequency = RegExp(r'^[A-Za-z][A-Za-z-]*$');
final _dimension = RegExp(r'^\d+x\d+$');
final _coordinate = RegExp(r'^\d+:[0-9a-f]{64}:.*$', dotAll: true);

bool _isValidUrl(String value, Set<String> schemes) {
  final uri = Uri.tryParse(value);
  return uri != null && schemes.contains(uri.scheme) && uri.host.isNotEmpty;
}

/// Returns null when [event] is not a classified listing
/// or is well formed; otherwise returns the rejection
/// reason. A published listing (kind 30402) needs a
/// non-blank description in `content` and a `title` tag; a
/// draft (kind 30403) may omit both. Both kinds need
/// exactly one non-empty `d` tag, and every known optional
/// tag present (`summary`, `location`, `published_at`,
/// `price`, `status`, `image`, `g`, `e`, `a`) must keep
/// the shape described in the library documentation.
String? invalidClassifiedReason(Event event) {
  if (event.kind != kindClassified && event.kind != kindDraftClassified) {
    return null;
  }
  final published = event.kind == kindClassified;
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-99)';

  if (published && event.content.trim().isEmpty) {
    return invalid('clasificado sin descripción en content');
  }
  // Editability lives in the `d` tag: without it, each
  // version would be a different listing and there would be
  // no replacement, nor a sold version overwriting it.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length != 2 || ds.single[1].isEmpty) {
    return invalid('clasificado exige exactamente un tag d no vacío');
  }

  for (final name in ['title', 'summary', 'location']) {
    final found = tags(name);
    if (found.length > 1) {
      return invalid('tag $name duplicado en clasificado');
    }
    if (found.isEmpty) {
      if (name == 'title' && published) {
        return invalid('clasificado exige tag title');
      }
      continue;
    }
    final tag = found.single;
    if (tag.length != 2 || tag[1].trim().isEmpty) {
      return invalid(
        'tag $name vacío o con elementos de más '
        'en clasificado',
      );
    }
  }

  final publishedAts = tags('published_at');
  if (publishedAts.length > 1) {
    return invalid('tag published_at duplicado en clasificado');
  }
  if (publishedAts.isNotEmpty) {
    final tag = publishedAts.single;
    final value = tag.length == 2 ? int.tryParse(tag[1]) : null;
    if (value == null || value < 0 || tag[1] != '$value') {
      return invalid(
        'published_at de clasificado no es '
        'timestamp unix en segundos',
      );
    }
    if (value > event.createdAt) {
      return invalid(
        'published_at de clasificado posterior '
        'al created_at del evento',
      );
    }
  }

  final prices = tags('price');
  if (prices.length > 1) {
    return invalid('tag price duplicado en clasificado');
  }
  if (prices.isNotEmpty) {
    final tag = prices.single;
    if (tag.length < 3 || tag.length > 4) {
      return invalid(
        'price de clasificado debe ser '
        '["price", "<número>", "<moneda>", "<frecuencia?>"]',
      );
    }
    if (!_number.hasMatch(tag[1])) {
      return invalid(
        'price de clasificado con monto no numérico: '
        '${tag[1]}',
      );
    }
    if (!_currency.hasMatch(tag[2])) {
      return invalid(
        'price de clasificado con moneda que no es '
        'código de 3 letras: ${tag[2]}',
      );
    }
    if (tag.length == 4 && !_frequency.hasMatch(tag[3])) {
      return invalid(
        'price de clasificado con frecuencia que no '
        'es una palabra: ${tag[3]}',
      );
    }
  }

  final statuses = tags('status');
  if (statuses.length > 1) {
    return invalid('tag status duplicado en clasificado');
  }
  if (statuses.isNotEmpty &&
      (statuses.single.length != 2 ||
          (statuses.single[1] != 'active' && statuses.single[1] != 'sold'))) {
    return invalid('status de clasificado debe ser active o sold');
  }

  final imageUrls = <String>{};
  for (final tag in tags('image')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_isValidUrl(tag[1], {'http', 'https'})) {
      return invalid(
        'image de clasificado debe ser URL http(s) '
        'con dimensión opcional',
      );
    }
    if (tag.length == 3 && !_dimension.hasMatch(tag[2])) {
      return invalid(
        'image de clasificado con dimensión que no '
        'es WxH: ${tag[2]}',
      );
    }
    if (!imageUrls.add(tag[1])) {
      return invalid('image repetida en clasificado');
    }
  }

  final geohashes = <String>{};
  for (final tag in tags('g')) {
    if (tag.length != 2 || !_geohash.hasMatch(tag[1])) {
      return invalid('tag g de clasificado debe ser un geohash');
    }
    if (!geohashes.add(tag[1])) {
      return invalid('tag g repetido en clasificado');
    }
  }

  // References from the spec example: `e` to an event and
  // `a` to an addressable event, with an optional ws(s)
  // relay hint.
  final references = <String>{};
  for (final tag in tags('e')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length == 3 && !_isValidUrl(tag[2], {'ws', 'wss'}))) {
      return invalid(
        'referencia e de clasificado debe ser id '
        'hex64 con relay hint ws(s) opcional',
      );
    }
    if (!references.add('e:${tag[1]}')) {
      return invalid('referencia e repetida en clasificado');
    }
  }
  for (final tag in tags('a')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_coordinate.hasMatch(tag[1]) ||
        (tag.length == 3 && !_isValidUrl(tag[2], {'ws', 'wss'}))) {
      return invalid(
        'referencia a de clasificado debe ser '
        'coordenada kind:pubkey:d con relay hint ws(s) opcional',
      );
    }
    if (!references.add('a:${tag[1]}')) {
      return invalid('referencia a repetida en clasificado');
    }
  }
  return null;
}
