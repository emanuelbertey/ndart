/// NIP-49: clave privada cifrada con contraseña (`ncryptsec`),
/// librería de cliente como NIP-19/44 — el relay nunca ve la
/// clave privada ni la contraseña, y un ncryptsec no se
/// publica en el relay (la spec lo desaconseja: juntar muchos
/// facilita crackearlos). Contraseña normalizada NFKC
/// (normalizacion_nfkc.dart), clave simétrica scrypt
/// (scrypt.dart, r=8, p=1) y XChaCha20-Poly1305
/// (xchacha20_poly1305.dart) con el byte de seguridad como
/// dato asociado; carga de 91 bytes en bech32.
///
/// logN por defecto 16 (64 MiB, tabla de la spec) y tope 20
/// (1 GiB) también al descifrar: un ncryptsec ajeno con logN
/// inflado no puede pedir 4 GiB para tumbar el proceso.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'bech32.dart';
import 'normalizacion_nfkc.dart';
import 'scrypt.dart';
import 'xchacha20_poly1305.dart';

const logNMaximoNip49 = 20;

Uint8List _aleatorios(int n) {
  final rnd = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => rnd.nextInt(256)));
}

Uint8List _claveSimetrica(String password, List<int> sal, int logN) =>
    scrypt(utf8.encode(normalizarNfkc(password)), sal, logN: logN);

/// Cifra la clave privada cruda de 32 bytes con [password].
/// [seguridad]: 0 si se sabe que se manejó insegura, 1 si no,
/// 2 si no se lleva registro (defecto). [sal] y [nonce] solo
/// para tests deterministas; en uso real van aleatorios.
String cifrarClavePrivadaNip49(List<int> privada, String password,
    {int logN = 16, int seguridad = 2, List<int>? sal, List<int>? nonce}) {
  if (privada.length != 32) {
    throw ArgumentError('NIP-49: la clave privada son 32 bytes crudos');
  }
  if (logN < 1 || logN > logNMaximoNip49) {
    throw ArgumentError('NIP-49: logN entre 1 y $logNMaximoNip49');
  }
  if (seguridad < 0 || seguridad > 2) {
    throw ArgumentError('NIP-49: byte de seguridad 0, 1 o 2');
  }
  final salReal = sal ?? _aleatorios(16);
  final nonceReal = nonce ?? _aleatorios(24);
  if (salReal.length != 16 || nonceReal.length != 24) {
    throw ArgumentError('NIP-49: sal de 16 bytes y nonce de 24');
  }
  final clave = _claveSimetrica(password, salReal, logN);
  try {
    final cifrado =
        cifrarXChaCha20Poly1305(clave, nonceReal, privada, [seguridad]);
    return bech32Codificar('ncryptsec', [
      2, // versión
      logN,
      ...salReal,
      ...nonceReal,
      seguridad,
      ...cifrado,
    ]);
  } finally {
    clave.fillRange(0, clave.length, 0);
  }
}

/// Descifra un `ncryptsec` con [password]: devuelve la clave
/// privada cruda, el byte de seguridad y el logN usado. Lanza
/// FormatException si el formato no es NIP-49 o la contraseña
/// no da (tag Poly1305).
({Uint8List privada, int seguridad, int logN}) descifrarClavePrivadaNip49(
    String ncryptsec, String password) {
  final (hrp, carga) = bech32Decodificar(ncryptsec);
  if (hrp != 'ncryptsec' || carga.length != 91) {
    throw const FormatException(
        'NIP-49: no es un ncryptsec de 91 bytes de carga');
  }
  if (carga[0] != 2) {
    throw FormatException('NIP-49: versión ${carga[0]} no soportada');
  }
  final logN = carga[1];
  if (logN < 1 || logN > logNMaximoNip49) {
    throw FormatException(
        'NIP-49: logN $logN fuera de rango (tope $logNMaximoNip49)');
  }
  final sal = carga.sublist(2, 18);
  final nonce = carga.sublist(18, 42);
  final seguridad = carga[42];
  if (seguridad > 2) {
    throw FormatException('NIP-49: byte de seguridad $seguridad inválido');
  }
  final clave = _claveSimetrica(password, sal, logN);
  try {
    final privada = descifrarXChaCha20Poly1305(
        clave, nonce, carga.sublist(43), [seguridad]);
    return (privada: privada, seguridad: seguridad, logN: logN);
  } finally {
    clave.fillRange(0, clave.length, 0);
  }
}
