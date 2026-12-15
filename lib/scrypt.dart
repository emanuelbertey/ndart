/// scrypt (RFC 7914) propio, para derivar la clave simétrica
/// de NIP-49 desde la contraseña: PBKDF2-HMAC-SHA256 (c=1) +
/// ROMix con BlockMix/Salsa20/8. La memoria es 128·r·N bytes
/// (64 MiB con logN=16, r=8, como la tabla de la spec); se
/// rechaza pedir más de 1 GiB para que un ncryptsec ajeno con
/// logN inflado no tumbe el proceso al descifrarlo.
///
/// A self-contained scrypt (RFC 7914) implementation used to
/// derive the NIP-49 symmetric key from a password:
/// PBKDF2-HMAC-SHA256 (c=1) plus ROMix with BlockMix and
/// Salsa20/8. Working memory is 128*r*N bytes (64 MiB at
/// logN=16, r=8, as in the spec table); requests above
/// 1 GiB are rejected so a foreign `ncryptsec` with an
/// inflated logN cannot bring the process down while being
/// decrypted.
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

Uint8List _pbkdf2(List<int> password, List<int> sal, int largo) {
  final hmac = Hmac(sha256, password);
  final salida = Uint8List(largo);
  var hecho = 0;
  for (var bloque = 1; hecho < largo; bloque++) {
    final u = hmac.convert([
      ...sal,
      (bloque >> 24) & 0xff,
      (bloque >> 16) & 0xff,
      (bloque >> 8) & 0xff,
      bloque & 0xff,
    ]).bytes;
    final n = largo - hecho < 32 ? largo - hecho : 32;
    salida.setRange(hecho, hecho + n, u);
    hecho += n;
  }
  return salida;
}

int _rotar(int v, int c) => ((v << c) | (v >> (32 - c))) & 0xffffffff;

/// Salsa20/8 sobre las 16 palabras en [x] desde [desde], en el
/// lugar, con la suma final del núcleo (RFC 7914 §8).
///
/// Salsa20/8 over the 16 words in [x] starting at [desde],
/// in place, with the final core addition (RFC 7914
/// section 8).
void _salsa208(Uint32List x, int desde) {
  var x0 = x[desde], x1 = x[desde + 1], x2 = x[desde + 2], x3 = x[desde + 3];
  var x4 = x[desde + 4],
      x5 = x[desde + 5],
      x6 = x[desde + 6],
      x7 = x[desde + 7];
  var x8 = x[desde + 8],
      x9 = x[desde + 9],
      x10 = x[desde + 10],
      x11 = x[desde + 11];
  var x12 = x[desde + 12],
      x13 = x[desde + 13],
      x14 = x[desde + 14],
      x15 = x[desde + 15];
  for (var ronda = 0; ronda < 4; ronda++) {
    x4 ^= _rotar((x0 + x12) & 0xffffffff, 7);
    x8 ^= _rotar((x4 + x0) & 0xffffffff, 9);
    x12 ^= _rotar((x8 + x4) & 0xffffffff, 13);
    x0 ^= _rotar((x12 + x8) & 0xffffffff, 18);
    x9 ^= _rotar((x5 + x1) & 0xffffffff, 7);
    x13 ^= _rotar((x9 + x5) & 0xffffffff, 9);
    x1 ^= _rotar((x13 + x9) & 0xffffffff, 13);
    x5 ^= _rotar((x1 + x13) & 0xffffffff, 18);
    x14 ^= _rotar((x10 + x6) & 0xffffffff, 7);
    x2 ^= _rotar((x14 + x10) & 0xffffffff, 9);
    x6 ^= _rotar((x2 + x14) & 0xffffffff, 13);
    x10 ^= _rotar((x6 + x2) & 0xffffffff, 18);
    x3 ^= _rotar((x15 + x11) & 0xffffffff, 7);
    x7 ^= _rotar((x3 + x15) & 0xffffffff, 9);
    x11 ^= _rotar((x7 + x3) & 0xffffffff, 13);
    x15 ^= _rotar((x11 + x7) & 0xffffffff, 18);
    x1 ^= _rotar((x0 + x3) & 0xffffffff, 7);
    x2 ^= _rotar((x1 + x0) & 0xffffffff, 9);
    x3 ^= _rotar((x2 + x1) & 0xffffffff, 13);
    x0 ^= _rotar((x3 + x2) & 0xffffffff, 18);
    x6 ^= _rotar((x5 + x4) & 0xffffffff, 7);
    x7 ^= _rotar((x6 + x5) & 0xffffffff, 9);
    x4 ^= _rotar((x7 + x6) & 0xffffffff, 13);
    x5 ^= _rotar((x4 + x7) & 0xffffffff, 18);
    x11 ^= _rotar((x10 + x9) & 0xffffffff, 7);
    x8 ^= _rotar((x11 + x10) & 0xffffffff, 9);
    x9 ^= _rotar((x8 + x11) & 0xffffffff, 13);
    x10 ^= _rotar((x9 + x8) & 0xffffffff, 18);
    x12 ^= _rotar((x15 + x14) & 0xffffffff, 7);
    x13 ^= _rotar((x12 + x15) & 0xffffffff, 9);
    x14 ^= _rotar((x13 + x12) & 0xffffffff, 13);
    x15 ^= _rotar((x14 + x13) & 0xffffffff, 18);
  }
  x[desde] = (x[desde] + x0) & 0xffffffff;
  x[desde + 1] = (x[desde + 1] + x1) & 0xffffffff;
  x[desde + 2] = (x[desde + 2] + x2) & 0xffffffff;
  x[desde + 3] = (x[desde + 3] + x3) & 0xffffffff;
  x[desde + 4] = (x[desde + 4] + x4) & 0xffffffff;
  x[desde + 5] = (x[desde + 5] + x5) & 0xffffffff;
  x[desde + 6] = (x[desde + 6] + x6) & 0xffffffff;
  x[desde + 7] = (x[desde + 7] + x7) & 0xffffffff;
  x[desde + 8] = (x[desde + 8] + x8) & 0xffffffff;
  x[desde + 9] = (x[desde + 9] + x9) & 0xffffffff;
  x[desde + 10] = (x[desde + 10] + x10) & 0xffffffff;
  x[desde + 11] = (x[desde + 11] + x11) & 0xffffffff;
  x[desde + 12] = (x[desde + 12] + x12) & 0xffffffff;
  x[desde + 13] = (x[desde + 13] + x13) & 0xffffffff;
  x[desde + 14] = (x[desde + 14] + x14) & 0xffffffff;
  x[desde + 15] = (x[desde + 15] + x15) & 0xffffffff;
}

/// BlockMix (RFC 7914 §9) en el lugar sobre [b] desde [desde]:
/// 2r bloques de 64 bytes; salida pares y después impares.
/// [y] es el buffer temporal del mismo tamaño.
///
/// BlockMix (RFC 7914 section 9) in place over [b] starting
/// at [desde]: 2r blocks of 64 bytes, output as even blocks
/// first and then odd ones. [y] is a scratch buffer of the
/// same size.
void _blockMix(Uint32List b, int desde, int r, Uint32List y) {
  final x = Uint32List(16);
  final ultimo = desde + (2 * r - 1) * 16;
  x.setRange(0, 16, b, ultimo);
  for (var i = 0; i < 2 * r; i++) {
    for (var k = 0; k < 16; k++) {
      x[k] ^= b[desde + i * 16 + k];
    }
    _salsa208(x, 0);
    y.setRange(i * 16, i * 16 + 16, x);
  }
  for (var i = 0; i < r; i++) {
    b.setRange(desde + i * 16, desde + i * 16 + 16, y, (2 * i) * 16);
    b.setRange(
        desde + (r + i) * 16, desde + (r + i) * 16 + 16, y, (2 * i + 1) * 16);
  }
}

/// ROMix (RFC 7914 §10) en el lugar sobre el chunk de [b] en
/// [desde] (128·r bytes), con N = 2^[logN].
///
/// ROMix (RFC 7914 section 10) in place over the chunk of
/// [b] at [desde] (128*r bytes), with N = 2 to the power
/// of [logN].
void _roMix(Uint32List b, int desde, int logN, int r) {
  final n = 1 << logN;
  final palabras = 32 * r;
  final v = Uint32List(n * palabras);
  final y = Uint32List(palabras);
  for (var i = 0; i < n; i++) {
    v.setRange(i * palabras, i * palabras + palabras, b, desde);
    _blockMix(b, desde, r, y);
  }
  for (var i = 0; i < n; i++) {
    // Integerify: primeros 64 bits little-endian del último
    // bloque; N es potencia de dos, alcanza la palabra baja.
    final j = b[desde + palabras - 16] & (n - 1);
    for (var k = 0; k < palabras; k++) {
      b[desde + k] ^= v[j * palabras + k];
    }
    _blockMix(b, desde, r, y);
  }
}

/// Deriva [largo] bytes de [password] y [sal] con scrypt
/// N=2^[logN], bloque [r] y paralelismo [p] (NIP-49: r=8, p=1,
/// largo=32). Lanza ArgumentError si los parámetros piden más
/// de 1 GiB de memoria de trabajo.
///
/// Derives [largo] bytes from [password] and the salt [sal]
/// with scrypt at N=2 to the power of [logN], block size
/// [r] and parallelism [p] (NIP-49 uses r=8, p=1 and
/// largo=32). Throws [ArgumentError] when the parameters
/// are out of range or would need more than 1 GiB of
/// working memory.
Uint8List scrypt(List<int> password, List<int> sal,
    {required int logN, int r = 8, int p = 1, int largo = 32}) {
  if (logN < 1 || logN > 30 || r < 1 || p < 1 || largo < 1) {
    throw ArgumentError('scrypt: parámetros fuera de rango');
  }
  final memoria = 128 * r * (1 << logN);
  if (memoria > 1024 * 1024 * 1024) {
    throw ArgumentError(
        'scrypt: logN=$logN r=$r pide ${memoria ~/ (1024 * 1024)} MiB, '
        'más del tope de 1 GiB');
  }
  final bBytes = _pbkdf2(password, sal, p * 128 * r);
  final b = Uint32List(p * 32 * r);
  final vista = ByteData.sublistView(bBytes);
  for (var i = 0; i < b.length; i++) {
    b[i] = vista.getUint32(i * 4, Endian.little);
  }
  for (var i = 0; i < p; i++) {
    _roMix(b, i * 32 * r, logN, r);
  }
  final bSalida = Uint8List(p * 128 * r);
  final vistaSalida = ByteData.sublistView(bSalida);
  for (var i = 0; i < b.length; i++) {
    vistaSalida.setUint32(i * 4, b[i], Endian.little);
  }
  return _pbkdf2(password, bSalida, largo);
}
