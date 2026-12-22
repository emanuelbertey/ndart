/// NIP-21: the `nostr:` URI scheme for linking NIP-19 entities
/// (`nostr:npub1...`, `nostr:nprofile1...`, `nostr:nevent1...`,
/// `nostr:naddr1...`, `nostr:note1...`). This is a client
/// library, like NIP-19: the relay does not enforce it in event
/// content, since an invalid mention in a note is free text and
/// is stored as-is; handling it is up to the reading client
/// (NIP-27). The one exclusion in the spec is `nsec`: a private
/// key never belongs in a shareable URI, so building or parsing
/// one is always rejected, without returning it.
library;

import 'nip19.dart';

/// Entities allowed after `nostr:`: every NIP-19 entity
/// except `nsec` (NIP-21 spec). `nrelay` is deprecated in
/// NIP-19 but still defined, so it is accepted as there.
const _allowed = {'npub', 'note', 'nprofile', 'nevent', 'naddr', 'nrelay'};

Nip19 _validate(String entity) {
  final decoded = decodeNip19(entity);
  if (!_allowed.contains(decoded.type)) {
    throw FormatException(
      'NIP-21: ${decoded.type} no va en una URI nostr: '
      '(una clave privada nunca se comparte por enlace)',
    );
  }
  return decoded;
}

/// Builds the `nostr:` URI for an already encoded NIP-19
/// entity. It validates the checksum and shape before returning
/// and normalizes to lowercase: all-uppercase bech32 is valid,
/// but lowercase is the canonical form for sharing. Throws
/// [FormatException] for an invalid entity or an `nsec`.
String uriNostr(String nip19Entity) {
  final entity = nip19Entity.trim();
  _validate(entity);
  return 'nostr:${entity.toLowerCase()}';
}

/// Builds a `nostr:npub1...` URI from a public key in hex.
/// Throws [FormatException] on bad hex.
String uriNpub(String publicKeyHex) => uriNostr(encodeNpub(publicKeyHex));

/// Builds a `nostr:note1...` URI from an event id in hex.
/// Throws [FormatException] on bad hex.
String uriNote(String eventIdHex) => uriNostr(encodeNote(eventIdHex));

/// Builds a `nostr:nprofile1...` URI from a public key in hex,
/// optionally with relay hints. Throws [FormatException] on
/// bad hex or an overlong relay URL.
String uriNprofile(String publicKeyHex, {List<String> relays = const []}) =>
    uriNostr(encodeNprofile(publicKeyHex, relays: relays));

/// Builds a `nostr:nevent1...` URI from an event id in hex,
/// optionally with relay hints, the author public key, and the
/// event kind. Throws [FormatException] on bad hex, an
/// out-of-range kind, or an overlong relay URL.
String uriNevent(
  String eventIdHex, {
  List<String> relays = const [],
  String? authorHex,
  int? kind,
}) => uriNostr(
  encodeNevent(eventIdHex, relays: relays, authorHex: authorHex, kind: kind),
);

/// Builds a `nostr:naddr1...` URI for an addressable event:
/// the `d` tag value, the author public key in hex, and the
/// kind, plus optional relay hints. Throws [FormatException]
/// on bad hex, an out-of-range kind, or an overlong value.
String uriNaddr(
  String d,
  String authorHex,
  int kind, {
  List<String> relays = const [],
}) => uriNostr(encodeNaddr(d, authorHex, kind, relays: relays));

/// Parses a `nostr:` URI and returns the decoded NIP-19 entity,
/// or throws [FormatException]. It is strict: the scheme is
/// `nostr:` with no `//`, path, query, or fragment, and no
/// surrounding whitespace, since that is text containing a URI
/// rather than the URI itself. The scheme is case-insensitive
/// (RFC 3986), and the bech32 entity may be all lowercase or
/// all uppercase. An `nsec` is always rejected.
Nip19 decodeNostrUri(String uri) {
  const scheme = 'nostr:';
  if (uri.length <= scheme.length ||
      uri.substring(0, scheme.length).toLowerCase() != scheme) {
    throw const FormatException('NIP-21: la URI debe empezar con nostr:');
  }
  final entity = uri.substring(scheme.length);
  if (entity.trim() != entity) {
    throw const FormatException('NIP-21: blancos alrededor de la entidad');
  }
  // Path/query/fragment: bech32 already rejects `/`, `?` and
  // `#`, but this keeps the reason clear and charset-free.
  if (entity.contains('/') || entity.contains('?') || entity.contains('#')) {
    throw const FormatException(
      'NIP-21: sin ruta, query ni fragmento tras nostr:',
    );
  }
  return _validate(entity);
}

/// Whether [uri] is a valid `nostr:` URI (never an `nsec`).
/// This is the non-throwing form of [decodeNostrUri].
bool isNostrUri(String uri) {
  try {
    decodeNostrUri(uri);
    return true;
  } on FormatException {
    return false;
  }
}
