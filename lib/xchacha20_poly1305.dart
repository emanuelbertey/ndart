/// XChaCha20-Poly1305 (the AEAD of RFC 8439 section 2.8
/// with a 24-byte nonce via HChaCha20), the cipher used by
/// NIP-49. Poly1305 is computed with [BigInt]: the data
/// here is a 32-byte key, so the limb-based version is not
/// needed; the tag comparison is constant-time.
library;

import 'dart:typed_data';

import 'chacha20.dart';

Uint8List _poly1305(List<int> key32, List<int> data) {
  var r = BigInt.zero;
  for (var i = 15; i >= 0; i--) {
    r = (r << 8) | BigInt.from(key32[i]);
  }
  r &= BigInt.parse('0ffffffc0ffffffc0ffffffc0fffffff', radix: 16);
  var s = BigInt.zero;
  for (var i = 31; i >= 16; i--) {
    s = (s << 8) | BigInt.from(key32[i]);
  }
  final p = (BigInt.one << 130) - BigInt.from(5);
  var acc = BigInt.zero;
  for (var from = 0; from < data.length; from += 16) {
    final to = from + 16 < data.length ? from + 16 : data.length;
    var n = BigInt.one << (8 * (to - from));
    for (var i = to - 1; i >= from; i--) {
      n |= BigInt.from(data[i]) << (8 * (i - from));
    }
    acc = ((acc + n) * r) % p;
  }
  final tag = (acc + s) & ((BigInt.one << 128) - BigInt.one);
  final output = Uint8List(16);
  var remainder = tag;
  for (var i = 0; i < 16; i++) {
    output[i] = (remainder & BigInt.from(0xff)).toInt();
    remainder >>= 8;
  }
  return output;
}

Uint8List _tag(
  List<int> key,
  List<int> nonce24,
  List<int> ciphertext,
  List<int> aad,
) {
  final subkey = hchacha20(key, nonce24.sublist(0, 16));
  final nonce12 = [0, 0, 0, 0, ...nonce24.sublist(16)];
  final polyKey = chacha20(subkey, nonce12, List.filled(32, 0));
  List<int> padding(List<int> x) => List.filled((16 - x.length % 16) % 16, 0);
  final macData = <int>[
    ...aad,
    ...padding(aad),
    ...ciphertext,
    ...padding(ciphertext),
  ];
  final lengths = ByteData(16)
    ..setUint64(0, aad.length, Endian.little)
    ..setUint64(8, ciphertext.length, Endian.little);
  macData.addAll(lengths.buffer.asUint8List());
  return _poly1305(polyKey, macData);
}

(List<int>, List<int>) _subkeyAndNonce(List<int> key, List<int> nonce24) {
  if (key.length != 32) {
    throw ArgumentError('XChaCha20-Poly1305: key de 32 bytes');
  }
  if (nonce24.length != 24) {
    throw ArgumentError('XChaCha20-Poly1305: nonce de 24 bytes');
  }
  return (
    hchacha20(key, nonce24.sublist(0, 16)),
    [0, 0, 0, 0, ...nonce24.sublist(16)],
  );
}

/// Encrypts [plaintext] with [aad] as authenticated
/// data, using a 32-byte [key] and a 24-byte
/// [nonce24]; returns ciphertext followed by the 16-byte
/// Poly1305 tag. Throws [ArgumentError] on a wrong key or
/// nonce length.
Uint8List encryptXChaCha20Poly1305(
  List<int> key,
  List<int> nonce24,
  List<int> plaintext,
  List<int> aad,
) {
  final (subkey, nonce12) = _subkeyAndNonce(key, nonce24);
  final ciphertext = chacha20(subkey, nonce12, plaintext, initialCounter: 1);
  return Uint8List.fromList([
    ...ciphertext,
    ..._tag(key, nonce24, ciphertext, aad),
  ]);
}

/// Decrypts [ciphertextAndTag] (ciphertext followed by its
/// 16-byte tag) with a 32-byte [key], a 24-byte
/// [nonce24] and the same [aad] used to encrypt. Throws
/// [FormatException] if the tag is missing or does not
/// match (wrong password or tampered data), without
/// returning any partial plaintext.
Uint8List decryptXChaCha20Poly1305(
  List<int> key,
  List<int> nonce24,
  List<int> ciphertextAndTag,
  List<int> aad,
) {
  if (ciphertextAndTag.length < 16) {
    throw const FormatException('XChaCha20-Poly1305: falta el tag');
  }
  final ciphertext = ciphertextAndTag.sublist(0, ciphertextAndTag.length - 16);
  final tag = ciphertextAndTag.sublist(ciphertextAndTag.length - 16);
  final expected = _tag(key, nonce24, ciphertext, aad);
  var difference = 0;
  for (var i = 0; i < 16; i++) {
    difference |= tag[i] ^ expected[i];
  }
  if (difference != 0) {
    throw const FormatException(
      'XChaCha20-Poly1305: tag inválido (contraseña incorrecta '
      'o data tocados)',
    );
  }
  final (subkey, nonce12) = _subkeyAndNonce(key, nonce24);
  return chacha20(subkey, nonce12, ciphertext, initialCounter: 1);
}
