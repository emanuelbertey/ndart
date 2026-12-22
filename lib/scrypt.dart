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

Uint8List _pbkdf2(List<int> password, List<int> salt, int length) {
  final hmac = Hmac(sha256, password);
  final output = Uint8List(length);
  var done = 0;
  for (var block = 1; done < length; block++) {
    final u = hmac.convert([
      ...salt,
      (block >> 24) & 0xff,
      (block >> 16) & 0xff,
      (block >> 8) & 0xff,
      block & 0xff,
    ]).bytes;
    final n = length - done < 32 ? length - done : 32;
    output.setRange(done, done + n, u);
    done += n;
  }
  return output;
}

int _rotate(int v, int c) => ((v << c) | (v >> (32 - c))) & 0xffffffff;

/// Salsa20/8 over the 16 words in [x] starting at [from],
/// in place, with the final core addition (RFC 7914
/// section 8).
void _salsa208(Uint32List x, int from) {
  var x0 = x[from], x1 = x[from + 1], x2 = x[from + 2], x3 = x[from + 3];
  var x4 = x[from + 4], x5 = x[from + 5], x6 = x[from + 6], x7 = x[from + 7];
  var x8 = x[from + 8],
      x9 = x[from + 9],
      x10 = x[from + 10],
      x11 = x[from + 11];
  var x12 = x[from + 12],
      x13 = x[from + 13],
      x14 = x[from + 14],
      x15 = x[from + 15];
  for (var round = 0; round < 4; round++) {
    x4 ^= _rotate((x0 + x12) & 0xffffffff, 7);
    x8 ^= _rotate((x4 + x0) & 0xffffffff, 9);
    x12 ^= _rotate((x8 + x4) & 0xffffffff, 13);
    x0 ^= _rotate((x12 + x8) & 0xffffffff, 18);
    x9 ^= _rotate((x5 + x1) & 0xffffffff, 7);
    x13 ^= _rotate((x9 + x5) & 0xffffffff, 9);
    x1 ^= _rotate((x13 + x9) & 0xffffffff, 13);
    x5 ^= _rotate((x1 + x13) & 0xffffffff, 18);
    x14 ^= _rotate((x10 + x6) & 0xffffffff, 7);
    x2 ^= _rotate((x14 + x10) & 0xffffffff, 9);
    x6 ^= _rotate((x2 + x14) & 0xffffffff, 13);
    x10 ^= _rotate((x6 + x2) & 0xffffffff, 18);
    x3 ^= _rotate((x15 + x11) & 0xffffffff, 7);
    x7 ^= _rotate((x3 + x15) & 0xffffffff, 9);
    x11 ^= _rotate((x7 + x3) & 0xffffffff, 13);
    x15 ^= _rotate((x11 + x7) & 0xffffffff, 18);
    x1 ^= _rotate((x0 + x3) & 0xffffffff, 7);
    x2 ^= _rotate((x1 + x0) & 0xffffffff, 9);
    x3 ^= _rotate((x2 + x1) & 0xffffffff, 13);
    x0 ^= _rotate((x3 + x2) & 0xffffffff, 18);
    x6 ^= _rotate((x5 + x4) & 0xffffffff, 7);
    x7 ^= _rotate((x6 + x5) & 0xffffffff, 9);
    x4 ^= _rotate((x7 + x6) & 0xffffffff, 13);
    x5 ^= _rotate((x4 + x7) & 0xffffffff, 18);
    x11 ^= _rotate((x10 + x9) & 0xffffffff, 7);
    x8 ^= _rotate((x11 + x10) & 0xffffffff, 9);
    x9 ^= _rotate((x8 + x11) & 0xffffffff, 13);
    x10 ^= _rotate((x9 + x8) & 0xffffffff, 18);
    x12 ^= _rotate((x15 + x14) & 0xffffffff, 7);
    x13 ^= _rotate((x12 + x15) & 0xffffffff, 9);
    x14 ^= _rotate((x13 + x12) & 0xffffffff, 13);
    x15 ^= _rotate((x14 + x13) & 0xffffffff, 18);
  }
  x[from] = (x[from] + x0) & 0xffffffff;
  x[from + 1] = (x[from + 1] + x1) & 0xffffffff;
  x[from + 2] = (x[from + 2] + x2) & 0xffffffff;
  x[from + 3] = (x[from + 3] + x3) & 0xffffffff;
  x[from + 4] = (x[from + 4] + x4) & 0xffffffff;
  x[from + 5] = (x[from + 5] + x5) & 0xffffffff;
  x[from + 6] = (x[from + 6] + x6) & 0xffffffff;
  x[from + 7] = (x[from + 7] + x7) & 0xffffffff;
  x[from + 8] = (x[from + 8] + x8) & 0xffffffff;
  x[from + 9] = (x[from + 9] + x9) & 0xffffffff;
  x[from + 10] = (x[from + 10] + x10) & 0xffffffff;
  x[from + 11] = (x[from + 11] + x11) & 0xffffffff;
  x[from + 12] = (x[from + 12] + x12) & 0xffffffff;
  x[from + 13] = (x[from + 13] + x13) & 0xffffffff;
  x[from + 14] = (x[from + 14] + x14) & 0xffffffff;
  x[from + 15] = (x[from + 15] + x15) & 0xffffffff;
}

/// BlockMix (RFC 7914 section 9) in place over [b] starting
/// at [from]: 2r blocks of 64 bytes, output as even blocks
/// first and then odd ones. [y] is a scratch buffer of the
/// same size.
void _blockMix(Uint32List b, int from, int r, Uint32List y) {
  final x = Uint32List(16);
  final last = from + (2 * r - 1) * 16;
  x.setRange(0, 16, b, last);
  for (var i = 0; i < 2 * r; i++) {
    for (var k = 0; k < 16; k++) {
      x[k] ^= b[from + i * 16 + k];
    }
    _salsa208(x, 0);
    y.setRange(i * 16, i * 16 + 16, x);
  }
  for (var i = 0; i < r; i++) {
    b.setRange(from + i * 16, from + i * 16 + 16, y, (2 * i) * 16);
    b.setRange(
      from + (r + i) * 16,
      from + (r + i) * 16 + 16,
      y,
      (2 * i + 1) * 16,
    );
  }
}

/// ROMix (RFC 7914 section 10) in place over the chunk of
/// [b] at [from] (128*r bytes), with N = 2 to the power
/// of [logN].
void _roMix(Uint32List b, int from, int logN, int r) {
  final n = 1 << logN;
  final words = 32 * r;
  final v = Uint32List(n * words);
  final y = Uint32List(words);
  for (var i = 0; i < n; i++) {
    v.setRange(i * words, i * words + words, b, from);
    _blockMix(b, from, r, y);
  }
  for (var i = 0; i < n; i++) {
    // Integerify: the first 64 little-endian bits of the last
    // block; N is a power of two, so the low word is enough.
    final j = b[from + words - 16] & (n - 1);
    for (var k = 0; k < words; k++) {
      b[from + k] ^= v[j * words + k];
    }
    _blockMix(b, from, r, y);
  }
}

/// Derives [length] bytes from [password] and [salt]
/// with scrypt at N=2 to the power of [logN], block size
/// [r] and parallelism [p] (NIP-49 uses r=8, p=1 and
/// length=32). Throws [ArgumentError] when the parameters
/// are out of range or would need more than 1 GiB of
/// working memory.
Uint8List scrypt(
  List<int> password,
  List<int> salt, {
  required int logN,
  int r = 8,
  int p = 1,
  int length = 32,
}) {
  if (logN < 1 || logN > 30 || r < 1 || p < 1 || length < 1) {
    throw ArgumentError('scrypt: parámetros fuera de rango');
  }
  final memory = 128 * r * (1 << logN);
  if (memory > 1024 * 1024 * 1024) {
    throw ArgumentError(
      'scrypt: logN=$logN r=$r pide ${memory ~/ (1024 * 1024)} MiB, '
      'más del tope de 1 GiB',
    );
  }
  final bBytes = _pbkdf2(password, salt, p * 128 * r);
  final b = Uint32List(p * 32 * r);
  final view = ByteData.sublistView(bBytes);
  for (var i = 0; i < b.length; i++) {
    b[i] = view.getUint32(i * 4, Endian.little);
  }
  for (var i = 0; i < p; i++) {
    _roMix(b, i * 32 * r, logN, r);
  }
  final bOutput = Uint8List(p * 128 * r);
  final outputView = ByteData.sublistView(bOutput);
  for (var i = 0; i < b.length; i++) {
    outputView.setUint32(i * 4, b[i], Endian.little);
  }
  return _pbkdf2(password, bOutput, length);
}
