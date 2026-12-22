/// NIP-49: a private key encrypted with a password
/// (`ncryptsec`), client-side library code like NIP-19/44 —
/// the relay never sees the private key or the password,
/// and an ncryptsec is not published to a relay (the spec
/// discourages it: collecting many of them makes cracking
/// easier). The password is NFKC-normalized
/// (nfkc_normalization.dart), the symmetric key comes from
/// scrypt (scrypt.dart, r=8, p=1) and encryption is
/// XChaCha20-Poly1305 (xchacha20_poly1305.dart) with the
/// security byte as associated data; the 91-byte payload
/// is bech32-encoded.
///
/// The default logN is 16 (64 MiB, the spec's table) and
/// the cap is 20 (1 GiB), also when decrypting: someone
/// else's ncryptsec with an inflated logN cannot demand
/// 4 GiB and take the process down.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'bech32.dart';
import 'nfkc_normalization.dart';
import 'scrypt.dart';
import 'xchacha20_poly1305.dart';

/// Highest accepted scrypt logN, when encrypting and when
/// decrypting alike (see the library doc above).
const maxLogNNip49 = 20;

Uint8List _randomBytes(int n) {
  final rnd = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => rnd.nextInt(256)));
}

Uint8List _symmetricKey(String password, List<int> salt, int logN) =>
    scrypt(utf8.encode(normalizeNfkc(password)), salt, logN: logN);

/// Encrypts the raw 32-byte private key with [password]
/// and returns the `ncryptsec` string. [security] is the
/// security byte: 0 if the key is known to have been
/// handled insecurely, 1 if it was not, 2 if no record is
/// kept (the default). [salt] (16 bytes) and [nonce]
/// (24 bytes) exist only for deterministic tests; in real
/// use they are drawn at random. Throws [ArgumentError]
/// for a key that is not 32 bytes, a logN outside 1 to
/// [maxLogNNip49], or a security byte outside 0 to 2.
String encryptPrivateKeyNip49(
  List<int> privateKey,
  String password, {
  int logN = 16,
  int security = 2,
  List<int>? salt,
  List<int>? nonce,
}) {
  if (privateKey.length != 32) {
    throw ArgumentError('NIP-49: la clave privada son 32 bytes crudos');
  }
  if (logN < 1 || logN > maxLogNNip49) {
    throw ArgumentError('NIP-49: logN entre 1 y $maxLogNNip49');
  }
  if (security < 0 || security > 2) {
    throw ArgumentError('NIP-49: byte de seguridad 0, 1 o 2');
  }
  final actualSalt = salt ?? _randomBytes(16);
  final actualNonce = nonce ?? _randomBytes(24);
  if (actualSalt.length != 16 || actualNonce.length != 24) {
    throw ArgumentError('NIP-49: sal de 16 bytes y nonce de 24');
  }
  final key = _symmetricKey(password, actualSalt, logN);
  try {
    final ciphertext = encryptXChaCha20Poly1305(key, actualNonce, privateKey, [
      security,
    ]);
    return bech32Encode('ncryptsec', [
      2, // version
      logN,
      ...actualSalt,
      ...actualNonce,
      security,
      ...ciphertext,
    ]);
  } finally {
    key.fillRange(0, key.length, 0);
  }
}

/// Decrypts an `ncryptsec` with [password]: returns the
/// raw private key, the security byte and the logN that
/// was used. Throws [FormatException] if the format is
/// not NIP-49 (wrong prefix, payload, version, logN or
/// security byte) or the password does not match (the
/// Poly1305 tag fails).
({Uint8List privateKey, int security, int logN}) decryptPrivateKeyNip49(
  String ncryptsec,
  String password,
) {
  final (hrp, payload) = bech32Decode(ncryptsec);
  if (hrp != 'ncryptsec' || payload.length != 91) {
    throw const FormatException(
      'NIP-49: no es un ncryptsec de 91 bytes de carga',
    );
  }
  if (payload[0] != 2) {
    throw FormatException('NIP-49: versión ${payload[0]} no soportada');
  }
  final logN = payload[1];
  if (logN < 1 || logN > maxLogNNip49) {
    throw FormatException(
      'NIP-49: logN $logN fuera de rango (tope $maxLogNNip49)',
    );
  }
  final salt = payload.sublist(2, 18);
  final nonce = payload.sublist(18, 42);
  final security = payload[42];
  if (security > 2) {
    throw FormatException('NIP-49: byte de seguridad $security inválido');
  }
  final key = _symmetricKey(password, salt, logN);
  try {
    final privateKey = decryptXChaCha20Poly1305(
      key,
      nonce,
      payload.sublist(43),
      [security],
    );
    return (privateKey: privateKey, security: security, logN: logN);
  } finally {
    key.fillRange(0, key.length, 0);
  }
}
