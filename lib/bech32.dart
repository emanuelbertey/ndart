/// Bech32 (BIP-173) encoding and decoding, the foundation of
/// NIP-19.
///
/// This is the low-level layer under every bech32 entity in
/// Nostr (`npub`, `nsec`, `note`, `nprofile`, `nevent`,
/// `naddr`, `nrelay`, `ncryptsec`): nip19.dart and nip49.dart
/// build their TLV payloads on top of these two functions,
/// and identity.dart derives the relay's own `npub` with
/// them. Only plain bech32 is supported, not bech32m: the
/// checksum constant is the BIP-173 one (polymod equal to 1),
/// which is what NIP-19 mandates. Decoding is strict on
/// purpose, because these strings carry keys and ids: mixed
/// case, a bad checksum or non-zero padding bits are all
/// rejected instead of being silently repaired.
library;

const _charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

int _polymod(List<int> values) {
  const gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  var chk = 1;
  for (final v in values) {
    final top = chk >> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (var i = 0; i < 5; i++) {
      if (((top >> i) & 1) == 1) chk ^= gen[i];
    }
  }
  return chk;
}

List<int> _expand(String hrp) => [
      ...hrp.codeUnits.map((c) => c >> 5),
      0,
      ...hrp.codeUnits.map((c) => c & 31)
    ];

List<int> _convert(List<int> data, int from, int to) {
  var acc = 0, bits = 0;
  final out = <int>[];
  final maxv = (1 << to) - 1;
  for (final value in data) {
    acc = (acc << from) | value;
    bits += from;
    while (bits >= to) {
      bits -= to;
      out.add((acc >> bits) & maxv);
    }
  }
  if (bits > 0) out.add((acc << (to - bits)) & maxv);
  return out;
}

/// Encodes [data] with the human-readable prefix [hrp], for
/// example a 32-byte `npub`.
///
/// The payload bytes are regrouped from 8-bit to 5-bit
/// values, a six-character checksum is appended, and the
/// result is `hrp`, the separator `1`, then the payload and
/// checksum in the bech32 charset, all lowercase. [hrp] is
/// taken as given, so callers pass the lowercase entity name
/// (`npub`, `note`, ...); [data] is the raw payload, for
/// the simple entities the 32 bytes of a key or an event id,
/// for the TLV ones the already assembled TLV bytes.
String bech32Encode(String hrp, List<int> data) {
  final converted = _convert(data, 8, 5);
  final polymod =
      _polymod([..._expand(hrp), ...converted, 0, 0, 0, 0, 0, 0]) ^ 1;
  final checksum = List.generate(6, (i) => (polymod >> (5 * (5 - i))) & 31);
  return '$hrp'
      '1${[...converted, ...checksum].map((v) => _charset[v]).join()}';
}

/// Decodes bech32 (not bech32m): returns the pair (hrp,
/// data), or throws a [FormatException].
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
(String, List<int>) bech32Decode(String text) {
  if (text.length > 5000) {
    throw const FormatException('bech32: más de 5000 caracteres');
  }
  if (text != text.toLowerCase() && text != text.toUpperCase()) {
    throw const FormatException('bech32: mezcla mayúsculas y minúsculas');
  }
  final lower = text.toLowerCase();
  final sep = lower.lastIndexOf('1');
  if (sep < 1 || sep + 7 > lower.length) {
    throw const FormatException('bech32: separador o largo inválido');
  }
  final hrp = lower.substring(0, sep);
  for (final c in hrp.codeUnits) {
    if (c < 33 || c > 126) {
      throw const FormatException('bech32: hrp fuera de rango');
    }
  }
  final data = <int>[];
  for (final c in lower.substring(sep + 1).split('')) {
    final v = _charset.indexOf(c);
    if (v < 0) throw FormatException('bech32: carácter inválido $c');
    data.add(v);
  }
  if (_polymod([..._expand(hrp), ...data]) != 1) {
    throw const FormatException('bech32: checksum inválido');
  }
  final payload = data.sublist(0, data.length - 6);
  // Strict 5-to-8-bit regrouping: fewer than 5 leftover
  // bits, and they must be zero (checked below).
  var acc = 0, bits = 0;
  final out = <int>[];
  for (final value in payload) {
    acc = (acc << 5) | value;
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
