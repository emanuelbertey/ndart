/// Claves Nostr y firma BIP-340 (Schnorr secp256k1).
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'curva.dart';
import 'hex.dart';

Uint8List hashEtiquetado(String etiqueta, List<List<int>> partes) {
  final tagHash = sha256.convert(utf8.encode(etiqueta)).bytes;
  return Uint8List.fromList(sha256.convert([
    ...tagHash,
    ...tagHash,
    for (final parte in partes) ...parte,
  ]).bytes);
}

class ClavesNostr {
  ClavesNostr(this.privada, this.publica);
  final String privada; // hex 32 bytes
  final String publica; // hex 32 bytes x-only

  factory ClavesNostr.generar() {
    final rnd = Random.secure();
    while (true) {
      final bytes =
          Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
      final d = aEntero(bytes);
      if (d == BigInt.zero || d >= n) continue;
      final punto = multiplicar(d, generador)!;
      final dEfectiva = punto.$2.isOdd ? n - d : d;
      return ClavesNostr(
          bytesAHex(aBytes(dEfectiva)), bytesAHex(aBytes(punto.$1)));
    }
  }

  /// Reconstruye el par desde la privada hex; deriva la pública x-only
  /// y ajusta la privada a y par (BIP-340), igual que [generar].
  factory ClavesNostr.desdePrivada(String privadaHex) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(privadaHex)) {
      throw FormatException('clave privada: se esperan 64 hex en minúscula');
    }
    final d = aEntero(hexABytes(privadaHex));
    if (d == BigInt.zero || d >= n) {
      throw FormatException('clave privada fuera de rango');
    }
    final punto = multiplicar(d, generador)!;
    final dEfectiva = punto.$2.isOdd ? n - d : d;
    return ClavesNostr(
        bytesAHex(aBytes(dEfectiva)), bytesAHex(aBytes(punto.$1)));
  }

  /// Firma BIP-340 de un mensaje de 32 bytes (el id del evento).
  /// [aux] solo para vectores oficiales; en uso real es aleatorio.
  String firmar(List<int> mensaje32, {List<int>? aux}) {
    if (aux != null && aux.length != 32) {
      throw ArgumentError('aux_rand BIP-340 de 32 bytes');
    }
    final d = aEntero(hexABytes(privada));
    final pub = hexABytes(publica);
    aux ??= Uint8List.fromList(
        List.generate(32, (_) => Random.secure().nextInt(256)));
    final t = aBytes(d ^ aEntero(hashEtiquetado('BIP0340/aux', [aux])));
    final k0 =
        aEntero(hashEtiquetado('BIP0340/nonce', [t, pub, mensaje32])) % n;
    if (k0 == BigInt.zero) throw StateError('nonce cero, reintentar');
    final r = multiplicar(k0, generador)!;
    final k = r.$2.isOdd ? n - k0 : k0;
    final e = aEntero(hashEtiquetado(
            'BIP0340/challenge', [aBytes(r.$1), pub, mensaje32])) %
        n;
    return bytesAHex([...aBytes(r.$1), ...aBytes((k + e * d) % n)]);
  }
}
