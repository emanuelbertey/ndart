/// NIP-73 external content identifiers, relay side: an `i`
/// tag references an outside object (a URL, a book, a
/// podcast, a place, a transaction…) and a `k` tag declares
/// its type, so clients can query by exact `#i` or by type
/// `#k`. In NIP-22 comments the root uses the uppercase
/// `I`/`K` pair with the same values. The relay validates
/// the normalized form from the spec table and that every
/// `i` has its `k` (and that no type `k` is orphaned or
/// mismatched), then stores, broadcasts and filters by
/// `#i`/`#k`/`#I`/`#K`.
///
/// The `i` tag of other NIPs is left alone: in kind 10011
/// it is the NIP-39 external identity, in kind 1063 the
/// NIP-94 infohash, in kind 2003 the NIP-35 catalog
/// reference, in kinds 5000-7000 the NIP-90 job input
/// (imdb:/tmdb:/tcat:…) and in kind 38383 the `k` is the
/// sell/buy side of a NIP-69 P2P order, not a type. In
/// kind 9802 highlights the NIP-84 spec uses the source
/// `i` without requiring `k`, so there `k` is optional but
/// must match when present. A numeric `k` is the referenced
/// kind of other NIPs (25/18/22/89), not a NIP-73 type.
/// Types outside the spec table are rejected, except
/// blockchain, where the chain name is free.
library;

import 'event.dart';

final _numeric = RegExp(r'^(0|[1-9]\d*)$');
final _isbn = RegExp(r'^isbn:(\d{9}[\dX]|\d{13})$');
final _geo = RegExp(r'^geo:[0-9bcdefghjkmnpqrstuvwxyz]{1,12}$');
final _osm = RegExp(r'^osm:(node|way|relation):[1-9]\d*$');
final _iso3166 = RegExp(r'^iso3166:[A-Z]{2}(-[A-Z0-9]{1,3})?$');
final _isan = RegExp(
  r'^isan:[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]$',
);
final _doi = RegExp(r'^doi:10\.\d{4,9}/\S+$');
final _hashtag = RegExp(r'^#[a-z0-9_][a-z0-9_-]*$');
final _podcast = RegExp(
  r'^podcast:(item:|publisher:)?guid:[A-Za-z0-9][A-Za-z0-9._-]*$',
);
final _blockchain = RegExp(r'^([a-z][a-z0-9-]*):(?:\d+:)?(tx|address):(\S+)$');
final _lowercaseHex = RegExp(r'^(0x)?[0-9a-f]+$');
final _address = RegExp(r'^[A-Za-z0-9]+$');

bool _urlWeb(String value, {required bool normalized}) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      value.contains(RegExp(r'\s'))) {
    return false;
  }
  if (!normalized) return true;
  // Normalized: no fragment and lowercase scheme/host, so
  // the same page does not split into two #i values.
  return uri.fragment.isEmpty &&
      !value.contains('#') &&
      value.startsWith('${uri.scheme}://${uri.host}');
}

/// Returns the NIP-73 type that an `i` tag value declares,
/// or null when [value] is not a well-formed identifier
/// from the spec table. The type is what the matching `k`
/// tag must carry: `web` for a normalized http(s) URL (no
/// fragment, lowercase scheme and host), `#` for a hashtag,
/// `isbn`, `geo`, `osm`, `iso3166`, `isan` or `doi` for
/// those prefixed forms, `podcast:guid` (or its `item:` /
/// `publisher:` variants) for podcast GUIDs, and
/// `&lt;chain>:tx` / `&lt;chain>:address` for blockchain
/// transactions and addresses, where the chain name is
/// free. Empty or space-padded values return null.
String? externalContentType(String value) {
  if (value.isEmpty || value.trim() != value) return null;
  if (value.startsWith('http://') || value.startsWith('https://')) {
    return _urlWeb(value, normalized: true) ? 'web' : null;
  }
  if (_hashtag.hasMatch(value)) return '#';
  if (_isbn.hasMatch(value)) return 'isbn';
  if (_geo.hasMatch(value)) return 'geo';
  if (_osm.hasMatch(value)) return 'osm';
  if (_iso3166.hasMatch(value)) return 'iso3166';
  if (_isan.hasMatch(value)) return 'isan';
  if (_doi.hasMatch(value) && value == value.toLowerCase()) return 'doi';
  final podcast = _podcast.firstMatch(value);
  if (podcast != null) {
    return 'podcast:${podcast.group(1) ?? ''}guid';
  }
  final chain = _blockchain.firstMatch(value);
  if (chain != null) {
    final rest = chain.group(3)!;
    if (chain.group(2) == 'tx') {
      // Lowercase hex txid (with 0x on EVM, without on bitcoin).
      return _lowercaseHex.hasMatch(rest) ? '${chain.group(1)}:tx' : null;
    }
    // Address: base58/bech32/hex per chain; with 0x it is
    // hex and goes lowercase, as the spec asks for EVM.
    final ok = rest.startsWith('0x')
        ? _lowercaseHex.hasMatch(rest)
        : _address.hasMatch(rest);
    return ok ? '${chain.group(1)}:address' : null;
  }
  return null;
}

/// Validates one letter pair (`i`/`k`, or the NIP-22 root
/// `I`/`K` pair).
String? _pair(
  Event event,
  String letterI,
  String letterK, {
  required bool requiresK,
}) {
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-73)';

  final iTags = tags(letterI);
  final kTags = tags(letterK);
  final types = <String>{};
  final seen = <String>{};
  for (final tag in iTags) {
    if (tag.length < 2 || tag.length > 3) {
      return invalid(
        'tag $letterI debe ser ["$letterI", <id>] con '
        'hint http(s) opcional',
      );
    }
    final type = externalContentType(tag[1]);
    if (type == null) {
      return invalid(
        'tag $letterI "${tag[1]}" no es un '
        'identificador externo normalizado de la tabla NIP-73 '
        '(web/isbn/geo/osm/iso3166/isan/doi/#/podcast/blockchain)',
      );
    }
    if (tag.length == 3 && !_urlWeb(tag[2], normalized: false)) {
      return invalid('hint del tag $letterI debe ser URL http(s)');
    }
    if (!seen.add(tag[1])) {
      return invalid('tag $letterI repetido: ${tag[1]}');
    }
    types.add(type);
  }

  final declared = <String>{};
  for (final tag in kTags) {
    if (tag.length != 2 || tag[1].isEmpty) {
      return invalid('tag $letterK debe ser ["$letterK", <tipo>]');
    }
    // Numeric k/K: referenced kind of another NIP, not a
    // NIP-73 type.
    if (_numeric.hasMatch(tag[1])) continue;
    if (!declared.add(tag[1])) {
      return invalid('tag $letterK repetido: ${tag[1]}');
    }
    if (!types.contains(tag[1])) {
      return invalid(
        'tag $letterK "${tag[1]}" sin tag $letterI '
        'de ese tipo',
      );
    }
  }
  if (requiresK) {
    for (final type in types) {
      if (!declared.contains(type)) {
        return invalid(
          'falta tag $letterK "$type" para el '
          'identificador externo $letterI',
        );
      }
    }
  }
  return null;
}

/// Returns null when [event] carries no NIP-73 `i`/`I`
/// tags or is well formed; otherwise a rejection reason.
/// Each `i` must be a normalized identifier from the spec
/// table (see [externalContentType]) with an optional
/// http(s) hint, must not repeat, and needs a `k` tag
/// declaring its type; a `k` type with no matching `i` is
/// also rejected, while a numeric `k` (the referenced kind
/// of other NIPs) is ignored. The uppercase `I`/`K` root
/// pair of NIP-22 comments is checked the same way. Kinds
/// where `i` or `k` means something else (10011, 1063,
/// 2003, 30385, 38383, 30063, 3063, 30166 and the DVM
/// range 5000-7000) are skipped, and in kind 9802
/// highlights the `k` is optional but must match when
/// present.
String? invalidExternalContentReason(Event event) {
  // `i` with another meaning: NIP-39 identity, NIP-94
  // infohash, NIP-35 catalog, NIP-90 DVM input, app id in
  // NIP-82 releases and assets.
  // 30385: the subject goes in the `d` and the `k` is its
  // NIP-73 type, with no companion `i` tag; assertions.dart
  // (NIP-85) validates it.
  if (event.kind == 10011 ||
      event.kind == 1063 ||
      event.kind == 2003 ||
      event.kind == 30385 ||
      event.kind == 38383 ||
      event.kind == 30063 ||
      event.kind == 3063 ||
      event.kind == 30166 ||
      (event.kind >= 5000 && event.kind <= 7000)) {
    return null;
  }
  // No i/I/k/K, no pair to validate (see Event.tagNames).
  final names = event.tagNames;
  if (!names.contains('i') &&
      !names.contains('I') &&
      !names.contains('k') &&
      !names.contains('K')) {
    return null;
  }
  // NIP-84: source `i` without a required `k` on 9802.
  final lowercase = _pair(event, 'i', 'k', requiresK: event.kind != 9802);
  if (lowercase != null) return lowercase;
  return _pair(event, 'I', 'K', requiresK: true);
}
