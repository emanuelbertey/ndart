/// NIP-19: entidades bech32 para mostrar/compartir (npub, nsec,
/// note, nprofile, nevent, naddr, nrelay). Es librería de cliente:
/// en el protocolo van hex, nunca estas cadenas. Los compuestos
/// llevan TLV (tipo 0 special, 1 relay, 2 author, 3 kind u32 BE);
/// al decodificar, TLV desconocidos se ignoran (spec).
library;

import 'dart:convert';

import 'bech32.dart';
import 'hex.dart';

/// Entidad NIP-19 decodificada. [especial] es el hex de 32 bytes
/// (npub/nsec/note/nprofile/nevent), el `d` (naddr) o la URL
/// (nrelay).
class Nip19 {
  const Nip19(this.tipo, this.especial,
      {this.relays = const [], this.autor, this.kind});

  final String tipo;
  final String especial;
  final List<String> relays;
  final String? autor;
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

String codificarNpub(String publicaHex) => _bare('npub', publicaHex);
String codificarNsec(String privadaHex) => _bare('nsec', privadaHex);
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

String codificarNprofile(String publicaHex,
        {List<String> relays = const []}) =>
    bech32Codificar('nprofile',
        [..._tlv(0, _hex64(publicaHex, 'nprofile')), ..._relaysTlv(relays)]);

String codificarNevent(String eventoIdHex,
        {List<String> relays = const [], String? autorHex, int? kind}) =>
    bech32Codificar('nevent', [
      ..._tlv(0, _hex64(eventoIdHex, 'nevent')),
      ..._relaysTlv(relays),
      if (autorHex != null) ..._tlv(2, _hex64(autorHex, 'autor')),
      if (kind != null) ..._kindTlv(kind),
    ]);

String codificarNaddr(String d, String autorHex, int kind,
        {List<String> relays = const []}) =>
    bech32Codificar('naddr', [
      ..._tlv(0, utf8.encode(d)),
      ..._relaysTlv(relays),
      ..._tlv(2, _hex64(autorHex, 'autor')),
      ..._kindTlv(kind),
    ]);

/// nrelay está deprecado en la spec; se soporta igual.
String codificarNrelay(String url) =>
    bech32Codificar('nrelay', _tlv(0, ascii.encode(url)));

/// Decodifica cualquier entidad NIP-19 o lanza FormatException.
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
