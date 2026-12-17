/// NIP-44 v2 completo, propio y sin dependencias nuevas: ECDH
/// secp256k1 + HKDF-SHA256 + padding + ChaCha20 + HMAC-SHA256,
/// payload base64. Es librería de cliente: el relay no cifra ni
/// descifra DM ajenos (no tiene las claves), queda para que un
/// cliente o el banco cifren antes de publicar el gift wrap.
/// Verificado contra los vectores oficiales de la spec
/// (`referencia/nips/44.md`), incluido el prefijo extendido de
/// 6 bytes para textos de 65536 bytes o más.
///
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

Uint8List _hmac(List<int> clave, List<int> datos) =>
    Uint8List.fromList(Hmac(sha256, clave).convert(datos).bytes);

/// Clave de conversación: HKDF-extract(salt 'nip44-v2', IKM =
/// x compartida del ECDH, sin hashear). Simétrica:
/// conv(a, B) == conv(b, A).
///
/// Conversation key: HKDF-extract with salt `nip44-v2` over
/// the unhashed ECDH shared x coordinate. Symmetric:
/// conv(a, B) == conv(b, A). Both keys are 64 lowercase hex
/// characters; throws [FormatException] for malformed keys, a
/// private key out of range, or a public key off the curve.
Uint8List claveConversacionNip44(String privadaHex, String publicKeyHex) {
  if (!_hex64.hasMatch(privadaHex) || !_hex64.hasMatch(publicKeyHex)) {
    throw FormatException('NIP-44: claves de 64 hex en minúscula');
  }
  final d = toInt(hexToBytes(privadaHex));
  if (d == BigInt.zero || d >= n) {
    throw FormatException('NIP-44: clave privada fuera de rango');
  }
  final punto = liftX(toInt(hexToBytes(publicKeyHex)));
  if (punto == null) {
    throw FormatException('NIP-44: clave pública fuera de la curva');
  }
  final compartido = multiply(d, punto);
  if (compartido == null) {
    throw FormatException('NIP-44: ECDH en el infinito');
  }
  return _hmac(utf8.encode('nip44-v2'), toBytes(compartido.$1));
}

/// Largo con relleno (sin contar el prefijo de largo).
///
/// Padded length for a plaintext of [largo] bytes, not
/// counting the length prefix: 32 up to 32 bytes, then the
/// spec's power-of-two chunk rounding.
int largoRellenoNip44(int largo) {
  if (largo <= 32) return 32;
  final siguientePotencia = 1 << (largo - 1).bitLength;
  final chunk = siguientePotencia <= 256 ? 32 : siguientePotencia ~/ 8;
  return chunk * (((largo - 1) ~/ chunk) + 1);
}

/// HKDF-expand(conversación, info = nonce, 76 bytes) partido en
/// clave ChaCha (32), nonce ChaCha (12) y clave HMAC (32).
(Uint8List, Uint8List, Uint8List) _clavesMensaje(
    List<int> conversacion, List<int> nonce) {
  if (conversacion.length != 32 || nonce.length != 32) {
    throw ArgumentError('NIP-44: conversación y nonce de 32 bytes');
  }
  final salida = <int>[];
  var bloque = <int>[];
  for (var i = 1; salida.length < 76; i++) {
    bloque = _hmac(conversacion, [...bloque, ...nonce, i]);
    salida.addAll(bloque);
  }
  return (
    Uint8List.fromList(salida.sublist(0, 32)),
    Uint8List.fromList(salida.sublist(32, 44)),
    Uint8List.fromList(salida.sublist(44, 76)),
  );
}

/// Cifra [texto] con la clave de conversación. [nonce] solo para
/// vectores de prueba; en uso real sale del CSPRNG y no se reusa.
///
/// Encrypts [texto] under a conversation key and returns the
/// base64 NIP-44 v2 payload. [nonce] is only for test
/// vectors; in real use it comes from the CSPRNG and is never
/// reused. Throws [ArgumentError] for empty text, text over
/// 4294967295 UTF-8 bytes, or a nonce that is not 32 bytes.
String cifrarNip44(String texto, List<int> conversacion, {List<int>? nonce}) {
  final plano = utf8.encode(texto);
  if (plano.isEmpty || plano.length > 4294967295) {
    throw ArgumentError('NIP-44: texto de 1 a 4294967295 bytes');
  }
  final nonceReal = nonce ??
      Uint8List.fromList(
          List.generate(32, (_) => Random.secure().nextInt(256)));
  if (nonceReal.length != 32) {
    throw ArgumentError('NIP-44: nonce de 32 bytes');
  }
  final (clave, nonceChacha, claveMac) =
      _clavesMensaje(conversacion, nonceReal);
  final prefijo = plano.length < 65536
      ? [plano.length >> 8, plano.length & 0xff]
      : [
          0,
          0,
          (plano.length >> 24) & 0xff,
          (plano.length >> 16) & 0xff,
          (plano.length >> 8) & 0xff,
          plano.length & 0xff,
        ];
  final relleno = Uint8List(prefijo.length + largoRellenoNip44(plano.length))
    ..setAll(0, prefijo)
    ..setAll(prefijo.length, plano);
  final cifrado = chacha20(clave, nonceChacha, relleno);
  final mac = _hmac(claveMac, [...nonceReal, ...cifrado]);
  return base64.encode([2, ...nonceReal, ...cifrado, ...mac]);
}

/// ¿[largo] puede salir de [largoRellenoNip44]? Múltiplo de 32
/// hasta 256; arriba, múltiplo del chunk de su potencia de dos.
bool _esLargoRelleno(int largo) {
  if (largo < 32 || largo % 32 != 0) return false;
  if (largo <= 256) return true;
  final chunk = 1 << ((largo - 1).bitLength - 3);
  return largo % chunk == 0;
}

/// Forma de payload NIP-44 v2 sin descifrar (para el relay, que
/// no tiene las claves): base64 canónico, byte de versión 2,
/// nonce 32 + cifrado con largo de relleno posible (prefijo de
/// 2 bytes, o de 6 desde 65536) + MAC 32. No prueba que el MAC
/// verifique ni que adentro haya un evento: eso lo sabe solo
/// quien descifra.
///
/// Shape check for a NIP-44 v2 payload without decrypting it
/// (for the relay, which holds no keys): canonical base64,
/// version byte 2, 32-byte nonce, ciphertext with a possible
/// padded length (2-byte prefix, or 6 bytes from 65536) and a
/// 32-byte MAC. It does not prove the MAC verifies or that an
/// event sits inside: only whoever decrypts knows that.
bool esPayloadNip44Valido(String payload) {
  if (payload.length < 132 || payload.startsWith('#')) return false;
  final Uint8List crudo;
  try {
    crudo = base64.decode(payload);
  } on FormatException {
    return false;
  }
  if (base64.encode(crudo) != payload) return false;
  if (crudo.length < 99 || crudo[0] != 2) return false;
  final cifrado = crudo.length - 65; // versión + nonce + MAC
  return _esLargoRelleno(cifrado - 2) ||
      (cifrado >= 65542 && _esLargoRelleno(cifrado - 6));
}

/// Descifra un payload NIP-44 v2. Lanza [FormatException] si la
/// versión no es 2, el MAC no coincide (comparación en tiempo
/// constante) o el relleno no cuadra.
///
/// Decrypts a NIP-44 v2 [payload] under a conversation key.
/// Throws [FormatException] if the version is not 2, the MAC
/// does not match (constant-time comparison), or the padding
/// does not add up.
String descifrarNip44(String payload, List<int> conversacion) {
  if (payload.startsWith('#')) {
    throw FormatException('NIP-44: versión no soportada');
  }
  if (payload.length < 132) {
    throw FormatException('NIP-44: payload demasiado corto');
  }
  final Uint8List crudo;
  try {
    crudo = base64.decode(payload);
  } on FormatException {
    throw FormatException('NIP-44: base64 inválido');
  }
  if (crudo.length < 99) {
    throw FormatException('NIP-44: datos demasiado cortos');
  }
  if (crudo[0] != 2) {
    throw FormatException('NIP-44: versión no soportada: ${crudo[0]}');
  }
  final nonce = crudo.sublist(1, 33);
  final cifrado = crudo.sublist(33, crudo.length - 32);
  final mac = crudo.sublist(crudo.length - 32);
  final (clave, nonceChacha, claveMac) = _clavesMensaje(conversacion, nonce);
  final esperado = _hmac(claveMac, [...nonce, ...cifrado]);
  var diferencia = 0;
  for (var i = 0; i < 32; i++) {
    diferencia |= mac[i] ^ esperado[i];
  }
  if (diferencia != 0) {
    throw FormatException('NIP-44: MAC inválido');
  }
  final relleno = chacha20(clave, nonceChacha, cifrado);
  final primero = (relleno[0] << 8) | relleno[1];
  final int largo;
  final int prefijo;
  if (primero == 0) {
    if (relleno.length < 6) {
      throw FormatException('NIP-44: relleno inválido');
    }
    largo = (relleno[2] << 24) |
        (relleno[3] << 16) |
        (relleno[4] << 8) |
        relleno[5];
    if (largo < 65536) {
      throw FormatException('NIP-44: relleno inválido');
    }
    prefijo = 6;
  } else {
    largo = primero;
    prefijo = 2;
  }
  if (largo == 0 || relleno.length != prefijo + largoRellenoNip44(largo)) {
    throw FormatException('NIP-44: relleno inválido');
  }
  return utf8.decode(relleno.sublist(prefijo, prefijo + largo));
}

/// Atajo de cliente: cifra de [privadaHex] para [publicKeyHex].
///
/// Client shortcut: encrypts [texto] from [privadaHex] to
/// [publicKeyHex], deriving the conversation key first.
String cifrarParaNip44(String texto, String privadaHex, String publicKeyHex) =>
    cifrarNip44(texto, claveConversacionNip44(privadaHex, publicKeyHex));

/// Atajo de cliente: descifra lo que mandó [publicKeyHex].
///
/// Client shortcut: decrypts a [payload] sent by
/// [publicKeyHex] to the owner of [privadaHex].
String descifrarDeNip44(
        String payload, String privadaHex, String publicKeyHex) =>
    descifrarNip44(payload, claveConversacionNip44(privadaHex, publicKeyHex));
