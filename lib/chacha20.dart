/// In-house ChaCha20 (RFC 8439): a 32-byte key, a 12-byte
/// nonce and a block counter starting at [initialCounter]
/// (0 in NIP-44; the NIP-49 AEAD uses block 0 for the
/// Poly1305 key and encrypts from block 1). Encryption and
/// decryption are the same operation (XOR with the key
/// stream). Also HChaCha20, the subkey derivation of
/// XChaCha20 (24-byte nonce, NIP-49).
library;

import 'dart:typed_data';

int _rotate(int v, int c) => ((v << c) | (v >> (32 - c))) & 0xffffffff;

void _quarterRound(List<int> s, int a, int b, int c, int d) {
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotate(s[d] ^ s[a], 16);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotate(s[b] ^ s[c], 12);
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotate(s[d] ^ s[a], 8);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotate(s[b] ^ s[c], 7);
}

void _rounds(List<int> s) {
  for (var round = 0; round < 10; round++) {
    _quarterRound(s, 0, 4, 8, 12);
    _quarterRound(s, 1, 5, 9, 13);
    _quarterRound(s, 2, 6, 10, 14);
    _quarterRound(s, 3, 7, 11, 15);
    _quarterRound(s, 0, 5, 10, 15);
    _quarterRound(s, 1, 6, 11, 12);
    _quarterRound(s, 2, 7, 8, 13);
    _quarterRound(s, 3, 4, 9, 14);
  }
}

int _word(List<int> bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

/// Encrypts or decrypts [data] with ChaCha20: a 32-byte
/// [key], a 12-byte [nonce] and a block counter
/// starting at [initialCounter]. The operation is its own
/// inverse, so the same call decrypts what it encrypted.
/// Throws [ArgumentError] on a wrong key or nonce length.
Uint8List chacha20(
  List<int> key,
  List<int> nonce,
  List<int> data, {
  int initialCounter = 0,
}) {
  if (key.length != 32) {
    throw ArgumentError('ChaCha20: key de 32 bytes');
  }
  if (nonce.length != 12) {
    throw ArgumentError('ChaCha20: nonce de 12 bytes');
  }
  // "expand 32-byte k" + key + counter + nonce, little-endian.
  final initial = <int>[
    0x61707865,
    0x3320646e,
    0x79622d32,
    0x6b206574,
    for (var i = 0; i < 8; i++) _word(key, i * 4),
    0,
    for (var i = 0; i < 3; i++) _word(nonce, i * 4),
  ];
  final output = Uint8List(data.length);
  for (var block = 0; block * 64 < data.length; block++) {
    initial[12] = initialCounter + block;
    final s = List<int>.of(initial);
    _rounds(s);
    final from = block * 64;
    final to = from + 64 < data.length ? from + 64 : data.length;
    for (var i = from; i < to; i++) {
      final word = (s[(i - from) ~/ 4] + initial[(i - from) ~/ 4]) & 0xffffffff;
      output[i] = data[i] ^ ((word >> ((i % 4) * 8)) & 0xff);
    }
  }
  return output;
}

/// HChaCha20: derives a 32-byte subkey from [key]
/// and the first 16 bytes of the XChaCha nonce, [nonce16];
/// unlike a ChaCha20 block there is no final addition of
/// the input state, and the output is state words 0-3 and
/// 12-15 after the rounds. Throws [ArgumentError] on a
/// wrong key or nonce length.
Uint8List hchacha20(List<int> key, List<int> nonce16) {
  if (key.length != 32) {
    throw ArgumentError('HChaCha20: key de 32 bytes');
  }
  if (nonce16.length != 16) {
    throw ArgumentError('HChaCha20: nonce de 16 bytes');
  }
  final s = <int>[
    0x61707865,
    0x3320646e,
    0x79622d32,
    0x6b206574,
    for (var i = 0; i < 8; i++) _word(key, i * 4),
    for (var i = 0; i < 4; i++) _word(nonce16, i * 4),
  ];
  _rounds(s);
  final output = Uint8List(32);
  final view = ByteData.sublistView(output);
  const indexes = [0, 1, 2, 3, 12, 13, 14, 15];
  for (var i = 0; i < 8; i++) {
    view.setUint32(i * 4, s[indexes[i]], Endian.little);
  }
  return output;
}
