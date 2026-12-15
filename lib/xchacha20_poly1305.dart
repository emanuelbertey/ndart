/// XChaCha20-Poly1305 (AEAD de RFC 8439 §2.8 con nonce de
/// 24 bytes vía HChaCha20), el cifrado de NIP-49. Poly1305 con
/// BigInt: los datos acá son una clave de 32 bytes, no hace
/// falta la versión por limbs; la comparación del tag es en
/// tiempo constante.
///
/// XChaCha20-Poly1305 (the AEAD of RFC 8439 section 2.8
/// with a 24-byte nonce via HChaCha20), the cipher used by
/// NIP-49. Poly1305 is computed with [BigInt]: the data
/// here is a 32-byte key, so the limb-based version is not
/// needed; the tag comparison is constant-time.
library;

import 'dart:typed_data';

import 'chacha20.dart';

Uint8List _poly1305(List<int> clave32, List<int> datos) {
  var r = BigInt.zero;
  for (var i = 15; i >= 0; i--) {
    r = (r << 8) | BigInt.from(clave32[i]);
  }
  r &= BigInt.parse('0ffffffc0ffffffc0ffffffc0fffffff', radix: 16);
  var s = BigInt.zero;
  for (var i = 31; i >= 16; i--) {
    s = (s << 8) | BigInt.from(clave32[i]);
  }
  final p = (BigInt.one << 130) - BigInt.from(5);
  var acc = BigInt.zero;
  for (var desde = 0; desde < datos.length; desde += 16) {
    final hasta = desde + 16 < datos.length ? desde + 16 : datos.length;
    var n = BigInt.one << (8 * (hasta - desde));
    for (var i = hasta - 1; i >= desde; i--) {
      n |= BigInt.from(datos[i]) << (8 * (i - desde));
    }
    acc = ((acc + n) * r) % p;
  }
  final tag = (acc + s) & ((BigInt.one << 128) - BigInt.one);
  final salida = Uint8List(16);
  var resto = tag;
  for (var i = 0; i < 16; i++) {
    salida[i] = (resto & BigInt.from(0xff)).toInt();
    resto >>= 8;
  }
  return salida;
}

Uint8List _tag(
    List<int> clave, List<int> nonce24, List<int> cifrado, List<int> aad) {
  final subclave = hchacha20(clave, nonce24.sublist(0, 16));
  final nonce12 = [0, 0, 0, 0, ...nonce24.sublist(16)];
  final clavePoly = chacha20(subclave, nonce12, List.filled(32, 0));
  List<int> relleno(List<int> x) => List.filled((16 - x.length % 16) % 16, 0);
  final macDatos = <int>[
    ...aad,
    ...relleno(aad),
    ...cifrado,
    ...relleno(cifrado),
  ];
  final largos = ByteData(16)
    ..setUint64(0, aad.length, Endian.little)
    ..setUint64(8, cifrado.length, Endian.little);
  macDatos.addAll(largos.buffer.asUint8List());
  return _poly1305(clavePoly, macDatos);
}

(List<int>, List<int>) _subclaveYNounce(List<int> clave, List<int> nonce24) {
  if (clave.length != 32) {
    throw ArgumentError('XChaCha20-Poly1305: clave de 32 bytes');
  }
  if (nonce24.length != 24) {
    throw ArgumentError('XChaCha20-Poly1305: nonce de 24 bytes');
  }
  return (
    hchacha20(clave, nonce24.sublist(0, 16)),
    [0, 0, 0, 0, ...nonce24.sublist(16)],
  );
}

/// Cifra [plano] con [aad] autenticado; devuelve
/// cifrado || tag de 16 bytes.
///
/// Encrypts [plano] (plaintext) with [aad] as authenticated
/// data, using a 32-byte [clave] (key) and a 24-byte
/// [nonce24]; returns ciphertext followed by the 16-byte
/// Poly1305 tag. Throws [ArgumentError] on a wrong key or
/// nonce length.
Uint8List cifrarXChaCha20Poly1305(
    List<int> clave, List<int> nonce24, List<int> plano, List<int> aad) {
  final (subclave, nonce12) = _subclaveYNounce(clave, nonce24);
  final cifrado = chacha20(subclave, nonce12, plano, contadorInicial: 1);
  return Uint8List.fromList(
      [...cifrado, ..._tag(clave, nonce24, cifrado, aad)]);
}

/// Descifra cifrado || tag; lanza FormatException si el tag no
/// coincide (contraseña incorrecta o datos tocados), sin
/// devolver texto plano parcial.
///
/// Decrypts [cifradoYTag] (ciphertext followed by its
/// 16-byte tag) with a 32-byte [clave] (key), a 24-byte
/// [nonce24] and the same [aad] used to encrypt. Throws
/// [FormatException] if the tag is missing or does not
/// match (wrong password or tampered data), without
/// returning any partial plaintext.
Uint8List descifrarXChaCha20Poly1305(
    List<int> clave, List<int> nonce24, List<int> cifradoYTag, List<int> aad) {
  if (cifradoYTag.length < 16) {
    throw const FormatException('XChaCha20-Poly1305: falta el tag');
  }
  final cifrado = cifradoYTag.sublist(0, cifradoYTag.length - 16);
  final tag = cifradoYTag.sublist(cifradoYTag.length - 16);
  final esperado = _tag(clave, nonce24, cifrado, aad);
  var diferencia = 0;
  for (var i = 0; i < 16; i++) {
    diferencia |= tag[i] ^ esperado[i];
  }
  if (diferencia != 0) {
    throw const FormatException(
        'XChaCha20-Poly1305: tag inválido (contraseña incorrecta '
        'o datos tocados)');
  }
  final (subclave, nonce12) = _subclaveYNounce(clave, nonce24);
  return chacha20(subclave, nonce12, cifrado, contadorInicial: 1);
}
