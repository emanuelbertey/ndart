/// Bech32 (BIP-173) codificar y decodificar, base de NIP-19.
///
/// Bech32 (BIP-173) encoding and decoding, the foundation of
/// NIP-19.
///
/// This is the low-level layer under every bech32 entity in
/// Nostr (`npub`, `nsec`, `note`, `nprofile`, `nevent`,
/// `naddr`, `nrelay`, `ncryptsec`): nip19.dart and nip49.dart
/// build their TLV payloads on top of these two functions,
/// and identidad.dart derives the relay's own `npub` with
/// them. Only plain bech32 is supported, not bech32m: the
/// checksum constant is the BIP-173 one (polymod equal to 1),
/// which is what NIP-19 mandates. Decoding is strict on
/// purpose, because these strings carry keys and ids: mixed
/// case, a bad checksum or non-zero padding bits are all
/// rejected instead of being silently repaired.
library;

const _charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

int _polymod(List<int> valores) {
  const gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  var chk = 1;
  for (final v in valores) {
    final top = chk >> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (var i = 0; i < 5; i++) {
      if (((top >> i) & 1) == 1) chk ^= gen[i];
    }
  }
  return chk;
}

List<int> _expandir(String hrp) => [
      ...hrp.codeUnits.map((c) => c >> 5),
      0,
      ...hrp.codeUnits.map((c) => c & 31)
    ];

List<int> _convertir(List<int> datos, int de, int a) {
  var acc = 0, bits = 0;
  final out = <int>[];
  final maxv = (1 << a) - 1;
  for (final valor in datos) {
    acc = (acc << de) | valor;
    bits += de;
    while (bits >= a) {
      bits -= a;
      out.add((acc >> bits) & maxv);
    }
  }
  if (bits > 0) out.add((acc << (a - bits)) & maxv);
  return out;
}

/// Codifica [datos] con prefijo [hrp], p. ej. npub de 32 bytes.
///
/// Encodes [datos] with the human-readable prefix [hrp], for
/// example a 32-byte `npub`.
///
/// The payload bytes are regrouped from 8-bit to 5-bit
/// values, a six-character checksum is appended, and the
/// result is `hrp`, the separator `1`, then the payload and
/// checksum in the bech32 charset, all lowercase. [hrp] is
/// taken as given, so callers pass the lowercase entity name
/// (`npub`, `note`, ...); [datos] is the raw payload, for
/// the simple entities the 32 bytes of a key or an event id,
/// for the TLV ones the already assembled TLV bytes.
String bech32Codificar(String hrp, List<int> datos) {
  final convertidos = _convertir(datos, 8, 5);
  final polymod =
      _polymod([..._expandir(hrp), ...convertidos, 0, 0, 0, 0, 0, 0]) ^ 1;
  final checksum = List.generate(6, (i) => (polymod >> (5 * (5 - i))) & 31);
  return '$hrp'
      '1${[...convertidos, ...checksum].map((v) => _charset[v]).join()}';
}

/// Decodifica bech32 (no bech32m): devuelve (hrp, datos) o lanza
/// FormatException. Estricto: sin mezcla de mayúsculas, checksum
/// válido, relleno de bits en cero (BIP-173).
///
/// Decodes bech32 (not bech32m): returns the pair (hrp,
/// datos), or throws a [FormatException].
///
/// Strict, per BIP-173: at most 5000 characters, no mixing
/// of upper and lower case (an all-uppercase string is
/// accepted and read as lowercase), a separator `1` with at
/// least one prefix character before it and six checksum
/// characters after the payload, prefix characters in the
/// printable ASCII range, payload characters only from the
/// bech32 charset, a valid checksum, and the leftover
/// padding bits after regrouping 5-bit values back to bytes
/// must be fewer than five and all zero. The returned prefix
/// is lowercase; deciding whether it is an entity the caller
/// accepts (`npub`, `nevent`, ...) is the caller's job, as
/// nip19.dart does.
(String, List<int>) bech32Decodificar(String texto) {
  if (texto.length > 5000) {
    throw const FormatException('bech32: más de 5000 caracteres');
  }
  if (texto != texto.toLowerCase() && texto != texto.toUpperCase()) {
    throw const FormatException('bech32: mezcla mayúsculas y minúsculas');
  }
  final bajo = texto.toLowerCase();
  final sep = bajo.lastIndexOf('1');
  if (sep < 1 || sep + 7 > bajo.length) {
    throw const FormatException('bech32: separador o largo inválido');
  }
  final hrp = bajo.substring(0, sep);
  for (final c in hrp.codeUnits) {
    if (c < 33 || c > 126) {
      throw const FormatException('bech32: hrp fuera de rango');
    }
  }
  final datos = <int>[];
  for (final c in bajo.substring(sep + 1).split('')) {
    final v = _charset.indexOf(c);
    if (v < 0) throw FormatException('bech32: carácter inválido $c');
    datos.add(v);
  }
  if (_polymod([..._expandir(hrp), ...datos]) != 1) {
    throw const FormatException('bech32: checksum inválido');
  }
  final utiles = datos.sublist(0, datos.length - 6);
  // 5 -> 8 bits estricto: sobran menos de 5 bits y en cero.
  // Strict 5-to-8-bit regrouping: fewer than 5 leftover
  // bits, and they must be zero (checked below).
  var acc = 0, bits = 0;
  final out = <int>[];
  for (final valor in utiles) {
    acc = (acc << 5) | valor;
    bits += 5;
    while (bits >= 8) {
      bits -= 8;
      out.add((acc >> bits) & 0xff);
    }
  }
  if (bits >= 5 || ((acc << (8 - bits)) & 0xff) != 0) {
    throw const FormatException('bech32: relleno de bits inválido');
  }
  return (hrp, out);
}
