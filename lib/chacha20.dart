/// ChaCha20 (RFC 8439) propio: clave de 32 bytes, nonce de
/// 12 bytes y contador desde [contadorInicial] (0 en NIP-44;
/// el AEAD de NIP-49 usa el bloque 0 para la clave Poly1305 y
/// cifra desde el 1). Cifra y descifra igual (XOR con el
/// flujo). También HChaCha20, la derivación de subclave de
/// XChaCha20 (nonce de 24 bytes, NIP-49).
///
/// In-house ChaCha20 (RFC 8439): a 32-byte key, a 12-byte
/// nonce and a block counter starting at [contadorInicial]
/// (0 in NIP-44; the NIP-49 AEAD uses block 0 for the
/// Poly1305 key and encrypts from block 1). Encryption and
/// decryption are the same operation (XOR with the key
/// stream). Also HChaCha20, the subkey derivation of
/// XChaCha20 (24-byte nonce, NIP-49).
library;

import 'dart:typed_data';

int _rotar(int v, int c) => ((v << c) | (v >> (32 - c))) & 0xffffffff;

void _cuarto(List<int> s, int a, int b, int c, int d) {
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotar(s[d] ^ s[a], 16);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotar(s[b] ^ s[c], 12);
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotar(s[d] ^ s[a], 8);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotar(s[b] ^ s[c], 7);
}

void _rondas(List<int> s) {
  for (var ronda = 0; ronda < 10; ronda++) {
    _cuarto(s, 0, 4, 8, 12);
    _cuarto(s, 1, 5, 9, 13);
    _cuarto(s, 2, 6, 10, 14);
    _cuarto(s, 3, 7, 11, 15);
    _cuarto(s, 0, 5, 10, 15);
    _cuarto(s, 1, 6, 11, 12);
    _cuarto(s, 2, 7, 8, 13);
    _cuarto(s, 3, 4, 9, 14);
  }
}

int _palabra(List<int> bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

/// Cifra o descifra [datos] con ChaCha20: [clave] de 32
/// bytes, [nonce] de 12 bytes y contador de bloque desde
/// [contadorInicial]. La operación es su propia inversa.
///
/// Encrypts or decrypts [datos] with ChaCha20: a 32-byte
/// [clave] (key), a 12-byte [nonce] and a block counter
/// starting at [contadorInicial]. The operation is its own
/// inverse, so the same call decrypts what it encrypted.
/// Throws [ArgumentError] on a wrong key or nonce length.
Uint8List chacha20(List<int> clave, List<int> nonce, List<int> datos,
    {int contadorInicial = 0}) {
  if (clave.length != 32) {
    throw ArgumentError('ChaCha20: clave de 32 bytes');
  }
  if (nonce.length != 12) {
    throw ArgumentError('ChaCha20: nonce de 12 bytes');
  }
  // "expand 32-byte k" + clave + contador + nonce, little-endian.
  final inicial = <int>[
    0x61707865,
    0x3320646e,
    0x79622d32,
    0x6b206574,
    for (var i = 0; i < 8; i++) _palabra(clave, i * 4),
    0,
    for (var i = 0; i < 3; i++) _palabra(nonce, i * 4),
  ];
  final salida = Uint8List(datos.length);
  for (var bloque = 0; bloque * 64 < datos.length; bloque++) {
    inicial[12] = contadorInicial + bloque;
    final s = List<int>.of(inicial);
    _rondas(s);
    final desde = bloque * 64;
    final hasta = desde + 64 < datos.length ? desde + 64 : datos.length;
    for (var i = desde; i < hasta; i++) {
      final palabra =
          (s[(i - desde) ~/ 4] + inicial[(i - desde) ~/ 4]) & 0xffffffff;
      salida[i] = datos[i] ^ ((palabra >> ((i % 4) * 8)) & 0xff);
    }
  }
  return salida;
}

/// HChaCha20: subclave de 32 bytes desde [clave] y los primeros
/// 16 bytes del nonce XChaCha; sin la suma final del bloque,
/// salida palabras 0-3 y 12-15 del estado tras las rondas.
///
/// HChaCha20: derives a 32-byte subkey from [clave] (key)
/// and the first 16 bytes of the XChaCha nonce, [nonce16];
/// unlike a ChaCha20 block there is no final addition of
/// the input state, and the output is state words 0-3 and
/// 12-15 after the rounds. Throws [ArgumentError] on a
/// wrong key or nonce length.
Uint8List hchacha20(List<int> clave, List<int> nonce16) {
  if (clave.length != 32) {
    throw ArgumentError('HChaCha20: clave de 32 bytes');
  }
  if (nonce16.length != 16) {
    throw ArgumentError('HChaCha20: nonce de 16 bytes');
  }
  final s = <int>[
    0x61707865,
    0x3320646e,
    0x79622d32,
    0x6b206574,
    for (var i = 0; i < 8; i++) _palabra(clave, i * 4),
    for (var i = 0; i < 4; i++) _palabra(nonce16, i * 4),
  ];
  _rondas(s);
  final salida = Uint8List(32);
  final vista = ByteData.sublistView(salida);
  const indices = [0, 1, 2, 3, 12, 13, 14, 15];
  for (var i = 0; i < 8; i++) {
    vista.setUint32(i * 4, s[indices[i]], Endian.little);
  }
  return salida;
}
