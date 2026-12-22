/// NIP-19: bech32 entities for display and sharing (`npub`,
/// `nsec`, `note`, `nprofile`, `nevent`, `naddr`, `nrelay`).
/// This is a client library: the protocol itself carries hex,
/// never these strings. The compound entities hold TLV entries
/// (type 0 special, 1 relay, 2 author, 3 kind as a big-endian
/// u32); when decoding, unknown TLV types are ignored, as the
/// spec requires.
library;

import 'dart:convert';

import 'bech32.dart';
import 'hex.dart';

/// A decoded NIP-19 entity. [special] is the 32-byte hex value
/// (`npub`/`nsec`/`note`/`nprofile`/`nevent`), the `d` tag value
/// (`naddr`), or the URL (`nrelay`).
class Nip19 {
  /// Creates a decoded entity; see the class docs for the fields.
  const Nip19(
    this.type,
    this.special, {
    this.relays = const [],
    this.author,
    this.kind,
  });

  /// The bech32 prefix: `npub`, `nsec`, `note`, `nprofile`,
  /// `nevent`, `naddr`, or `nrelay`.
  final String type;

  /// The special payload: 32-byte hex, a `d` value, or a URL,
  /// depending on [type].
  final String special;

  /// Relay hints from the TLV entries, in the order found;
  /// empty for the bare entities.
  final List<String> relays;

  /// Author public key as hex, when the entity carries one
  /// (`nevent`, `naddr`); otherwise `null`.
  final String? author;

  /// Event kind, when the entity carries one (`nevent`,
  /// `naddr`); otherwise `null`.
  final int? kind;
}

bool _isHex64(String s) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(s);

List<int> _hex64(String hex, String what) {
  if (!_isHex64(hex)) {
    throw FormatException('NIP-19: $what debe ser hex de 64');
  }
  return hexToBytes(hex.toLowerCase());
}

String _bare(String type, String hex) => bech32Encode(type, _hex64(hex, type));

/// Encodes a public key (64 hex characters) as an `npub`.
/// Throws [FormatException] if the hex is not 64 characters.
String encodeNpub(String publicKeyHex) => _bare('npub', publicKeyHex);

/// Encodes a private key (64 hex characters) as an `nsec`.
/// Throws [FormatException] if the hex is not 64 characters.
/// Handle the result as a secret: anyone holding it owns the key.
String encodeNsec(String privateKeyHex) => _bare('nsec', privateKeyHex);

/// Encodes an event id (64 hex characters) as a `note`.
/// Throws [FormatException] if the hex is not 64 characters.
String encodeNote(String eventIdHex) => _bare('note', eventIdHex);

List<int> _tlv(int type, List<int> value) {
  if (value.length > 255) {
    throw FormatException('NIP-19: TLV $type de más de 255 bytes');
  }
  return [type, value.length, ...value];
}

List<int> _relaysTlv(List<String> relays) => [
  for (final r in relays) ..._tlv(1, ascii.encode(r)),
];

List<int> _kindTlv(int kind) {
  if (kind < 0 || kind > 0xffffffff) {
    throw FormatException('NIP-19: kind fuera de u32: $kind');
  }
  return _tlv(3, [
    (kind >> 24) & 0xff,
    (kind >> 16) & 0xff,
    (kind >> 8) & 0xff,
    kind & 0xff,
  ]);
}

/// Encodes a public key as an `nprofile`, optionally with relay
/// hints where that profile can be found. Throws
/// [FormatException] on bad hex or an overlong relay URL.
String encodeNprofile(String publicKeyHex, {List<String> relays = const []}) =>
    bech32Encode('nprofile', [
      ..._tlv(0, _hex64(publicKeyHex, 'nprofile')),
      ..._relaysTlv(relays),
    ]);

/// Encodes an event id as an `nevent`, optionally with relay
/// hints, the author public key, and the event kind. Throws
/// [FormatException] on bad hex, an out-of-range kind, or an
/// overlong relay URL.
String encodeNevent(
  String eventIdHex, {
  List<String> relays = const [],
  String? authorHex,
  int? kind,
}) => bech32Encode('nevent', [
  ..._tlv(0, _hex64(eventIdHex, 'nevent')),
  ..._relaysTlv(relays),
  if (authorHex != null) ..._tlv(2, _hex64(authorHex, 'autor')),
  if (kind != null) ..._kindTlv(kind),
]);

/// Encodes an addressable event coordinate as an `naddr`: the
/// `d` tag value, the author public key, and the kind, plus
/// optional relay hints. Throws [FormatException] on bad hex,
/// an out-of-range kind, or an overlong value.
String encodeNaddr(
  String d,
  String authorHex,
  int kind, {
  List<String> relays = const [],
}) => bech32Encode('naddr', [
  ..._tlv(0, utf8.encode(d)),
  ..._relaysTlv(relays),
  ..._tlv(2, _hex64(authorHex, 'autor')),
  ..._kindTlv(kind),
]);

/// Encodes a relay URL as an `nrelay`. The spec deprecates this
/// entity; it is supported anyway for compatibility.
String encodeNrelay(String url) =>
    bech32Encode('nrelay', _tlv(0, ascii.encode(url)));

/// Decodes any NIP-19 entity into a [Nip19], or throws
/// [FormatException] if the string is not a valid entity: bad
/// checksum, unknown prefix, wrong payload length, truncated or
/// repeated TLV entries, or an `naddr` without author and kind.
/// Unknown TLV types are ignored, as the spec requires.
Nip19 decodeNip19(String text) {
  final (type, data) = bech32Decode(text.trim());
  if (type == 'npub' || type == 'nsec' || type == 'note') {
    if (data.length != 32) {
      throw FormatException('NIP-19: $type debe llevar 32 bytes');
    }
    return Nip19(type, bytesToHex(data));
  }
  if (!{'nprofile', 'nevent', 'naddr', 'nrelay'}.contains(type)) {
    throw FormatException('NIP-19: prefijo desconocido $type');
  }
  List<int>? special, author;
  int? kind;
  final relays = <String>[];
  var i = 0;
  while (i < data.length) {
    if (i + 2 > data.length || i + 2 + data[i + 1] > data.length) {
      throw const FormatException('NIP-19: TLV truncado');
    }
    final t = data[i];
    final value = data.sublist(i + 2, i + 2 + data[i + 1]);
    i += 2 + value.length;
    switch (t) {
      case 0:
        if (special != null) {
          throw const FormatException('NIP-19: special repetido');
        }
        special = value;
      case 1:
        relays.add(ascii.decode(value));
      case 2:
        if (author != null || value.length != 32) {
          throw const FormatException('NIP-19: author inválido');
        }
        author = value;
      case 3:
        if (kind != null || value.length != 4) {
          throw const FormatException('NIP-19: kind inválido');
        }
        kind = (value[0] << 24) | (value[1] << 16) | (value[2] << 8) | value[3];
      default:
        break; // Unknown TLV: ignored, as the spec requires.
    }
  }
  if (special == null) {
    throw FormatException('NIP-19: $type sin special');
  }
  switch (type) {
    case 'nprofile':
      if (special.length != 32) {
        throw const FormatException('NIP-19: nprofile sin pubkey de 32');
      }
      return Nip19(type, bytesToHex(special), relays: relays);
    case 'nevent':
      if (special.length != 32) {
        throw const FormatException('NIP-19: nevent sin id de 32');
      }
      return Nip19(
        type,
        bytesToHex(special),
        relays: relays,
        author: author == null ? null : bytesToHex(author),
        kind: kind,
      );
    case 'naddr':
      if (author == null || kind == null) {
        throw const FormatException('NIP-19: naddr exige author y kind');
      }
      return Nip19(
        type,
        utf8.decode(special),
        relays: relays,
        author: bytesToHex(author),
        kind: kind,
      );
    default: // nrelay
      return Nip19(type, ascii.decode(special), relays: relays);
  }
}
