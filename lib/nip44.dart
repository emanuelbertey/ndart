/// Complete NIP-44 v2, implemented here with no new
/// dependencies: secp256k1 ECDH + HKDF-SHA256 + padding +
/// ChaCha20 + HMAC-SHA256, base64 payload. It is a client
/// library: the relay never encrypts or decrypts other
/// people's DMs (it does not hold their keys); it exists so a
/// client can encrypt before publishing a gift wrap. Verified
/// against the official spec vectors, including the extended
/// 6-byte length prefix for plaintexts of 65536 bytes or more.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'chacha20.dart';
import 'curve.dart';
import 'hex.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

Uint8List _hmac(List<int> key, List<int> data) =>
    Uint8List.fromList(Hmac(sha256, key).convert(data).bytes);

/// Conversation key: HKDF-extract with salt `nip44-v2` over
/// the unhashed ECDH shared x coordinate. Symmetric:
/// conv(a, B) == conv(b, A). Both keys are 64 lowercase hex
/// characters; throws [FormatException] for malformed keys, a
/// private key out of range, or a public key off the curve.
Uint8List conversationKeyNip44(String privateKeyHex, String publicKeyHex) {
  if (!_hex64.hasMatch(privateKeyHex) || !_hex64.hasMatch(publicKeyHex)) {
    throw FormatException('NIP-44: claves de 64 hex en minúscula');
  }
  final d = toInt(hexToBytes(privateKeyHex));
  if (d == BigInt.zero || d >= n) {
    throw FormatException('NIP-44: clave privada fuera de rango');
  }
  final point = liftX(toInt(hexToBytes(publicKeyHex)));
  if (point == null) {
    throw FormatException('NIP-44: clave pública fuera de la curva');
  }
  final shared = multiply(d, point);
  if (shared == null) {
    throw FormatException('NIP-44: ECDH en el infinito');
  }
  return _hmac(utf8.encode('nip44-v2'), toBytes(shared.$1));
}

/// Padded length for a plaintext of [length] bytes, not
/// counting the length prefix: 32 up to 32 bytes, then the
/// spec's power-of-two chunk rounding.
int paddedLengthNip44(int length) {
  if (length <= 32) return 32;
  final nextPower = 1 << (length - 1).bitLength;
  final chunk = nextPower <= 256 ? 32 : nextPower ~/ 8;
  return chunk * (((length - 1) ~/ chunk) + 1);
}

/// HKDF-expand(conversation key, info = nonce, 76 bytes),
/// split into the ChaCha key (32), ChaCha nonce (12) and
/// HMAC key (32).
(Uint8List, Uint8List, Uint8List) _messageKeys(
    List<int> conversationKey, List<int> nonce) {
  if (conversationKey.length != 32 || nonce.length != 32) {
    throw ArgumentError('NIP-44: conversación y nonce de 32 bytes');
  }
  final output = <int>[];
  var block = <int>[];
  for (var i = 1; output.length < 76; i++) {
    block = _hmac(conversationKey, [...block, ...nonce, i]);
    output.addAll(block);
  }
  return (
    Uint8List.fromList(output.sublist(0, 32)),
    Uint8List.fromList(output.sublist(32, 44)),
    Uint8List.fromList(output.sublist(44, 76)),
  );
}

/// Encrypts [text] under a conversation key and returns the
/// base64 NIP-44 v2 payload. [nonce] is only for test
/// vectors; in real use it comes from the CSPRNG and is never
/// reused. Throws [ArgumentError] for empty text, text over
/// 4294967295 UTF-8 bytes, or a nonce that is not 32 bytes.
String encryptNip44(String text, List<int> conversationKey,
    {List<int>? nonce}) {
  final plaintext = utf8.encode(text);
  if (plaintext.isEmpty || plaintext.length > 4294967295) {
    throw ArgumentError('NIP-44: texto de 1 a 4294967295 bytes');
  }
  final actualNonce = nonce ??
      Uint8List.fromList(
          List.generate(32, (_) => Random.secure().nextInt(256)));
  if (actualNonce.length != 32) {
    throw ArgumentError('NIP-44: nonce de 32 bytes');
  }
  final (key, chachaNonce, macKey) = _messageKeys(conversationKey, actualNonce);
  final prefix = plaintext.length < 65536
      ? [plaintext.length >> 8, plaintext.length & 0xff]
      : [
          0,
          0,
          (plaintext.length >> 24) & 0xff,
          (plaintext.length >> 16) & 0xff,
          (plaintext.length >> 8) & 0xff,
          plaintext.length & 0xff,
        ];
  final padded = Uint8List(prefix.length + paddedLengthNip44(plaintext.length))
    ..setAll(0, prefix)
    ..setAll(prefix.length, plaintext);
  final ciphertext = chacha20(key, chachaNonce, padded);
  final mac = _hmac(macKey, [...actualNonce, ...ciphertext]);
  return base64.encode([2, ...actualNonce, ...ciphertext, ...mac]);
}

/// Can [length] come out of [paddedLengthNip44]? A multiple
/// of 32 up to 256; above that, a multiple of its
/// power-of-two chunk.
bool _isPaddedLength(int length) {
  if (length < 32 || length % 32 != 0) return false;
  if (length <= 256) return true;
  final chunk = 1 << ((length - 1).bitLength - 3);
  return length % chunk == 0;
}

/// Shape check for a NIP-44 v2 payload without decrypting it
/// (for the relay, which holds no keys): canonical base64,
/// version byte 2, 32-byte nonce, ciphertext with a possible
/// padded length (2-byte prefix, or 6 bytes from 65536) and a
/// 32-byte MAC. It does not prove the MAC verifies or that an
/// event sits inside: only whoever decrypts knows that.
bool isValidNip44Payload(String payload) {
  if (payload.length < 132 || payload.startsWith('#')) return false;
  final Uint8List raw;
  try {
    raw = base64.decode(payload);
  } on FormatException {
    return false;
  }
  if (base64.encode(raw) != payload) return false;
  if (raw.length < 99 || raw[0] != 2) return false;
  final ciphertext = raw.length - 65; // version + nonce + MAC
  return _isPaddedLength(ciphertext - 2) ||
      (ciphertext >= 65542 && _isPaddedLength(ciphertext - 6));
}

/// Decrypts a NIP-44 v2 [payload] under a conversation key.
/// Throws [FormatException] if the version is not 2, the MAC
/// does not match (constant-time comparison), or the padding
/// does not add up.
String decryptNip44(String payload, List<int> conversationKey) {
  if (payload.startsWith('#')) {
    throw FormatException('NIP-44: versión no soportada');
  }
  if (payload.length < 132) {
    throw FormatException('NIP-44: payload demasiado corto');
  }
  final Uint8List raw;
  try {
    raw = base64.decode(payload);
  } on FormatException {
    throw FormatException('NIP-44: base64 inválido');
  }
  if (raw.length < 99) {
    throw FormatException('NIP-44: datos demasiado cortos');
  }
  if (raw[0] != 2) {
    throw FormatException('NIP-44: versión no soportada: ${raw[0]}');
  }
  final nonce = raw.sublist(1, 33);
  final ciphertext = raw.sublist(33, raw.length - 32);
  final mac = raw.sublist(raw.length - 32);
  final (key, chachaNonce, macKey) = _messageKeys(conversationKey, nonce);
  final expected = _hmac(macKey, [...nonce, ...ciphertext]);
  var difference = 0;
  for (var i = 0; i < 32; i++) {
    difference |= mac[i] ^ expected[i];
  }
  if (difference != 0) {
    throw FormatException('NIP-44: MAC inválido');
  }
  final padded = chacha20(key, chachaNonce, ciphertext);
  final first = (padded[0] << 8) | padded[1];
  final int length;
  final int prefix;
  if (first == 0) {
    if (padded.length < 6) {
      throw FormatException('NIP-44: relleno inválido');
    }
    length =
        (padded[2] << 24) | (padded[3] << 16) | (padded[4] << 8) | padded[5];
    if (length < 65536) {
      throw FormatException('NIP-44: relleno inválido');
    }
    prefix = 6;
  } else {
    length = first;
    prefix = 2;
  }
  if (length == 0 || padded.length != prefix + paddedLengthNip44(length)) {
    throw FormatException('NIP-44: relleno inválido');
  }
  return utf8.decode(padded.sublist(prefix, prefix + length));
}

/// Client shortcut: encrypts [text] from [privateKeyHex] to
/// [publicKeyHex], deriving the conversation key first.
String encryptForNip44(
        String text, String privateKeyHex, String publicKeyHex) =>
    encryptNip44(text, conversationKeyNip44(privateKeyHex, publicKeyHex));

/// Client shortcut: decrypts a [payload] sent by
/// [publicKeyHex] to the owner of [privateKeyHex].
String decryptFromNip44(
        String payload, String privateKeyHex, String publicKeyHex) =>
    decryptNip44(payload, conversationKeyNip44(privateKeyHex, publicKeyHex));
