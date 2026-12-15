/// NIP-19: entidades bech32 para mostrar/compartir (npub, nsec,
/// note, nprofile, nevent, naddr, nrelay). Es librería de cliente:
/// en el protocolo van hex, nunca estas cadenas. Los compuestos
/// llevan TLV (tipo 0 special, 1 relay, 2 author, 3 kind u32 BE);
/// al decodificar, TLV desconocidos se ignoran (spec).
///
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

/// Entidad NIP-19 decodificada. [especial] es el hex de 32 bytes
/// (npub/nsec/note/nprofile/nevent), el `d` (naddr) o la URL
/// (nrelay).
///
/// A decoded NIP-19 entity. [especial] is the 32-byte hex value
/// (`npub`/`nsec`/`note`/`nprofile`/`nevent`), the `d` tag value
/// (`naddr`), or the URL (`nrelay`).
class Nip19 {
  /// Creates a decoded entity; see the class docs for the fields.
  const Nip19(this.tipo, this.especial,
      {this.relays = const [], this.autor, this.kind});

  /// The bech32 prefix: `npub`, `nsec`, `note`, `nprofile`,
  /// `nevent`, `naddr`, or `nrelay`.
  final String tipo;

  /// The special payload: 32-byte hex, a `d` value, or a URL,
  /// depending on [tipo].
  final String especial;

  /// Relay hints from the TLV entries, in the order found;
  /// empty for the bare entities.
  final List<String> relays;

  /// Author public key as hex, when the entity carries one
  /// (`nevent`, `naddr`); otherwise `null`.
  final String? autor;

  /// Event kind, when the entity carries one (`nevent`,
  /// `naddr`); otherwise `null`.
  final int? kind;
}

bool _esHex64(String s) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(s);

List<int> _hex64(String hex, String que) {
  if (!_esHex64(hex)) {
    throw FormatException('NIP-19: $que debe ser hex de 64');
  }
  return hexABytes(hex.toLowerCase());
}

String _bare(String tipo, String hex) =>
    bech32Codificar(tipo, _hex64(hex, tipo));

/// Encodes a public key (64 hex characters) as an `npub`.
/// Throws [FormatException] if the hex is not 64 characters.
String codificarNpub(String publicaHex) => _bare('npub', publicaHex);

/// Encodes a private key (64 hex characters) as an `nsec`.
/// Throws [FormatException] if the hex is not 64 characters.
/// Handle the result as a secret: anyone holding it owns the key.
String codificarNsec(String privadaHex) => _bare('nsec', privadaHex);

/// Encodes an event id (64 hex characters) as a `note`.
/// Throws [FormatException] if the hex is not 64 characters.
String codificarNote(String eventoIdHex) => _bare('note', eventoIdHex);

List<int> _tlv(int tipo, List<int> valor) {
  if (valor.length > 255) {
    throw FormatException('NIP-19: TLV $tipo de más de 255 bytes');
  }
  return [tipo, valor.length, ...valor];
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
String codificarNprofile(String publicaHex, {List<String> relays = const []}) =>
    bech32Codificar('nprofile',
        [..._tlv(0, _hex64(publicaHex, 'nprofile')), ..._relaysTlv(relays)]);

/// Encodes an event id as an `nevent`, optionally with relay
/// hints, the author public key, and the event kind. Throws
/// [FormatException] on bad hex, an out-of-range kind, or an
/// overlong relay URL.
String codificarNevent(String eventoIdHex,
        {List<String> relays = const [], String? autorHex, int? kind}) =>
    bech32Codificar('nevent', [
      ..._tlv(0, _hex64(eventoIdHex, 'nevent')),
      ..._relaysTlv(relays),
      if (autorHex != null) ..._tlv(2, _hex64(autorHex, 'autor')),
      if (kind != null) ..._kindTlv(kind),
    ]);

/// Encodes an addressable event coordinate as an `naddr`: the
/// `d` tag value, the author public key, and the kind, plus
/// optional relay hints. Throws [FormatException] on bad hex,
/// an out-of-range kind, or an overlong value.
String codificarNaddr(String d, String autorHex, int kind,
        {List<String> relays = const []}) =>
    bech32Codificar('naddr', [
      ..._tlv(0, utf8.encode(d)),
      ..._relaysTlv(relays),
      ..._tlv(2, _hex64(autorHex, 'autor')),
      ..._kindTlv(kind),
    ]);

/// nrelay está deprecado en la spec; se soporta igual.
///
/// Encodes a relay URL as an `nrelay`. The spec deprecates this
/// entity; it is supported anyway for compatibility.
String codificarNrelay(String url) =>
    bech32Codificar('nrelay', _tlv(0, ascii.encode(url)));

/// Decodifica cualquier entidad NIP-19 o lanza FormatException.
///
/// Decodes any NIP-19 entity into a [Nip19], or throws
/// [FormatException] if the string is not a valid entity: bad
/// checksum, unknown prefix, wrong payload length, truncated or
/// repeated TLV entries, or an `naddr` without author and kind.
/// Unknown TLV types are ignored, as the spec requires.
Nip19 decodificarNip19(String texto) {
  final (tipo, datos) = bech32Decodificar(texto.trim());
  if (tipo == 'npub' || tipo == 'nsec' || tipo == 'note') {
    if (datos.length != 32) {
      throw FormatException('NIP-19: $tipo debe llevar 32 bytes');
    }
    return Nip19(tipo, bytesAHex(datos));
  }
  if (!{'nprofile', 'nevent', 'naddr', 'nrelay'}.contains(tipo)) {
    throw FormatException('NIP-19: prefijo desconocido $tipo');
  }
  List<int>? especial, autor;
  int? kind;
  final relays = <String>[];
  var i = 0;
  while (i < datos.length) {
    if (i + 2 > datos.length || i + 2 + datos[i + 1] > datos.length) {
      throw const FormatException('NIP-19: TLV truncado');
    }
    final t = datos[i];
    final valor = datos.sublist(i + 2, i + 2 + datos[i + 1]);
    i += 2 + valor.length;
    switch (t) {
      case 0:
        if (especial != null) {
          throw const FormatException('NIP-19: special repetido');
        }
        especial = valor;
      case 1:
        relays.add(ascii.decode(valor));
      case 2:
        if (autor != null || valor.length != 32) {
          throw const FormatException('NIP-19: author inválido');
        }
        autor = valor;
      case 3:
        if (kind != null || valor.length != 4) {
          throw const FormatException('NIP-19: kind inválido');
        }
        kind = (valor[0] << 24) | (valor[1] << 16) | (valor[2] << 8) | valor[3];
      default:
        break; // TLV desconocido: se ignora, como manda la spec.
    }
  }
  if (especial == null) {
    throw FormatException('NIP-19: $tipo sin special');
  }
  switch (tipo) {
    case 'nprofile':
      if (especial.length != 32) {
        throw const FormatException('NIP-19: nprofile sin pubkey de 32');
      }
      return Nip19(tipo, bytesAHex(especial), relays: relays);
    case 'nevent':
      if (especial.length != 32) {
        throw const FormatException('NIP-19: nevent sin id de 32');
      }
      return Nip19(tipo, bytesAHex(especial),
          relays: relays,
          autor: autor == null ? null : bytesAHex(autor),
          kind: kind);
    case 'naddr':
      if (autor == null || kind == null) {
        throw const FormatException('NIP-19: naddr exige author y kind');
      }
      return Nip19(tipo, utf8.decode(especial),
          relays: relays, autor: bytesAHex(autor), kind: kind);
    default: // nrelay
      return Nip19(tipo, ascii.decode(especial), relays: relays);
  }
}
