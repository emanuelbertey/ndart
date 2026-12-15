/// Claves Nostr y firma BIP-340 (Schnorr secp256k1).
///
/// Nostr keys and BIP-340 signing (Schnorr over secp256k1).
///
/// This is the signing side of NIP-01: [ClavesNostr] holds a
/// key pair, generates fresh ones, rebuilds a pair from a
/// stored private key, and produces the 64-byte Schnorr
/// signature every event carries. Signature checking lives
/// in verificar.dart; event id computation and signing an
/// event end to end live in evento.dart.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'curva.dart';
import 'hex.dart';

/// BIP-340 tagged hash: SHA-256 of the tag hash repeated
/// twice followed by [partes] concatenated. The tag (for
/// example `BIP0340/challenge`) domain-separates each use,
/// so a hash made for one purpose can never be replayed as
/// another. Returns the 32 raw hash bytes.
Uint8List hashEtiquetado(String etiqueta, List<List<int>> partes) {
  final tagHash = sha256.convert(utf8.encode(etiqueta)).bytes;
  return Uint8List.fromList(sha256.convert([
    ...tagHash,
    ...tagHash,
    for (final parte in partes) ...parte,
  ]).bytes);
}

/// A Nostr key pair: the private key and the x-only public
/// key, both as lowercase hex. The public key is the
/// identity other clients and relays see (`pubkey` in every
/// event); the private key never leaves the owner. Create
/// one with [ClavesNostr.generar] for a fresh identity or
/// [ClavesNostr.desdePrivada] to restore a stored one, and
/// sign with [firmar].
class ClavesNostr {
  /// Builds the pair directly from the two hex strings,
  /// without deriving or checking anything. Prefer
  /// [ClavesNostr.generar] or [ClavesNostr.desdePrivada],
  /// which guarantee the two halves match.
  ClavesNostr(this.privada, this.publica);

  /// Private key: 32 bytes as 64 lowercase hex characters.
  /// Adjusted so the public point has even y (BIP-340), so
  /// it may be the negation of the secret originally drawn
  /// or supplied; it always matches [publica].
  final String privada; // hex 32 bytes

  /// Public key: the x coordinate only, 32 bytes as 64
  /// lowercase hex characters. This is the `pubkey` that
  /// goes into every signed event.
  final String publica; // hex 32 bytes x-only

  /// Generates a fresh key pair from a secure random
  /// source, retrying until the secret is in range. The
  /// private key is adjusted to even y (BIP-340), so the
  /// pair is ready to sign.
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
  ///
  /// Rebuilds the pair from a stored private key in hex:
  /// derives the x-only public key and adjusts the private
  /// key to even y (BIP-340), exactly like [generar]. The
  /// stored [privada] may therefore differ from the input
  /// (its negation) while naming the same identity.
  /// Throws a [FormatException] unless the input is 64
  /// lowercase hex characters naming a secret in range.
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
  ///
  /// BIP-340 Schnorr signature over a 32-byte message (in
  /// Nostr, the event id), returned as 128 lowercase hex
  /// characters. [aux] is the 32-byte auxiliary randomness
  /// BIP-340 mixes into the nonce; leave it null in real
  /// use so it is drawn securely at random, and pass it
  /// only to reproduce the official test vectors. Signing
  /// the same message twice therefore yields different,
  /// equally valid signatures.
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
