/// NIP-21: esquema URI `nostr:` para enlazar entidades NIP-19
/// (`nostr:npub1…`, `nostr:nprofile1…`, `nostr:nevent1…`,
/// `nostr:naddr1…`, `nostr:note1…`). Es librería de cliente, como
/// NIP-19: el relay no la exige en el `content` —una mención
/// inválida en una nota es texto libre y entra igual, tratarla es
/// del cliente lector (NIP-27)—. La única exclusión de la spec es
/// `nsec`: una clave privada nunca va en una URI compartible, así
/// que armarla o parsearla se rechaza siempre, sin devolverla.
///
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

/// Entidades que pueden ir tras `nostr:`: todas las de NIP-19
/// menos `nsec` (spec NIP-21). `nrelay` está deprecado en NIP-19
/// pero sigue definido, así que se acepta igual que ahí.
const _permitidas = {'npub', 'note', 'nprofile', 'nevent', 'naddr', 'nrelay'};

Nip19 _validar(String entidad) {
  final decodificada = decodeNip19(entidad);
  if (!_permitidas.contains(decodificada.tipo)) {
    throw FormatException(
        'NIP-21: ${decodificada.tipo} no va en una URI nostr: '
        '(una clave privada nunca se comparte por enlace)');
  }
  return decodificada;
}

/// Arma la URI `nostr:` de una entidad NIP-19 ya codificada.
/// Valida checksum y forma antes de devolverla y normaliza a
/// minúsculas (bech32 en mayúsculas totales vale, pero la forma
/// canónica para compartir es minúscula).
///
/// Builds the `nostr:` URI for an already encoded NIP-19
/// entity. It validates the checksum and shape before returning
/// and normalizes to lowercase: all-uppercase bech32 is valid,
/// but lowercase is the canonical form for sharing. Throws
/// [FormatException] for an invalid entity or an `nsec`.
String uriNostr(String entidadNip19) {
  final entidad = entidadNip19.trim();
  _validar(entidad);
  return 'nostr:${entidad.toLowerCase()}';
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
String uriNevent(String eventIdHex,
        {List<String> relays = const [], String? authorHex, int? kind}) =>
    uriNostr(encodeNevent(eventIdHex,
        relays: relays, authorHex: authorHex, kind: kind));

/// Builds a `nostr:naddr1...` URI for an addressable event:
/// the `d` tag value, the author public key in hex, and the
/// kind, plus optional relay hints. Throws [FormatException]
/// on bad hex, an out-of-range kind, or an overlong value.
String uriNaddr(String d, String authorHex, int kind,
        {List<String> relays = const []}) =>
    uriNostr(encodeNaddr(d, authorHex, kind, relays: relays));

/// Parsea una URI `nostr:` y devuelve la entidad NIP-19
/// decodificada, o lanza [FormatException]. Estricto: el esquema
/// es `nostr:` sin `//`, sin ruta, query ni fragmento, y sin
/// blancos alrededor —eso ya no es la URI, es texto que la
/// contiene—; el esquema no distingue mayúsculas (RFC 3986) y la
/// entidad bech32 vale toda en minúsculas o toda en mayúsculas.
///
/// Parses a `nostr:` URI and returns the decoded NIP-19 entity,
/// or throws [FormatException]. It is strict: the scheme is
/// `nostr:` with no `//`, path, query, or fragment, and no
/// surrounding whitespace, since that is text containing a URI
/// rather than the URI itself. The scheme is case-insensitive
/// (RFC 3986), and the bech32 entity may be all lowercase or
/// all uppercase. An `nsec` is always rejected.
Nip19 decodeNostrUri(String uri) {
  const esquema = 'nostr:';
  if (uri.length <= esquema.length ||
      uri.substring(0, esquema.length).toLowerCase() != esquema) {
    throw const FormatException('NIP-21: la URI debe empezar con nostr:');
  }
  final entidad = uri.substring(esquema.length);
  if (entidad.trim() != entidad) {
    throw const FormatException('NIP-21: blancos alrededor de la entidad');
  }
  // Ruta/query/fragmento: bech32 ya rechaza `/`, `?` y `#`, pero
  // el motivo queda claro acá y no depende del charset.
  if (entidad.contains('/') || entidad.contains('?') || entidad.contains('#')) {
    throw const FormatException(
        'NIP-21: sin ruta, query ni fragmento tras nostr:');
  }
  return _validar(entidad);
}

/// ¿Es [uri] una URI `nostr:` válida (sin `nsec`)?
///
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
