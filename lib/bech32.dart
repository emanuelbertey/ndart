/// Bech32 (BIP-173) codificar y decodificar, base de NIP-19.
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
