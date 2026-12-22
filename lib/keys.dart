/// Nostr keys and BIP-340 signing (Schnorr over secp256k1).
///
/// This is the signing side of NIP-01: [NostrKeys] holds a
/// key pair, generates fresh ones, rebuilds a pair from a
/// stored private key, and produces the 64-byte Schnorr
/// signature every event carries. Signature checking lives
/// in verify.dart; event id computation and signing an
/// event end to end live in event.dart.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'curve.dart';
import 'hex.dart';
import 'relay_config.dart';
import 'secp256k1_native.dart';

/// Tag prefixes for [taggedHash]: the 64 bytes made of the
/// tag hash repeated twice, per tag. The relay hashes with
/// the same three BIP-340 tags for every signature, so
/// recomputing the tag hash and spreading the parts into a
/// growable list each time cost more than the hash itself.
/// Bounded: past [_maxCachedPrefixes] distinct tags a prefix
/// is recomputed on each call instead of stored, so callers
/// passing arbitrary tags cannot grow this without limit.
/// A cached prefix is never handed out; it is copied into
/// the fresh buffer that gets hashed.
final _taggedHashPrefixes = <String, Uint8List>{};
const _maxCachedPrefixes = 32;

/// BIP-340 tagged hash: SHA-256 of the tag hash repeated
/// twice followed by [parts] concatenated. The tag (for
/// example `BIP0340/challenge`) domain-separates each use,
/// so a hash made for one purpose can never be replayed as
/// another. Returns the 32 raw hash bytes.
Uint8List taggedHash(String tag, List<List<int>> parts) {
  var prefix = _taggedHashPrefixes[tag];
  if (prefix == null) {
    final tagHash = sha256.convert(utf8.encode(tag)).bytes;
    prefix = Uint8List(64)
      ..setRange(0, 32, tagHash)
      ..setRange(32, 64, tagHash);
    if (_taggedHashPrefixes.length < _maxCachedPrefixes) {
      _taggedHashPrefixes[tag] = prefix;
    }
  }
  var total = 64;
  for (final part in parts) {
    total += part.length;
  }
  final data = Uint8List(total)..setRange(0, 64, prefix);
  var offset = 64;
  for (final part in parts) {
    data.setRange(offset, offset + part.length, part);
    offset += part.length;
  }
  return Uint8List.fromList(sha256.convert(data).bytes);
}

/// A Nostr key pair: the private key and the x-only public
/// key, both as lowercase hex. The public key is the
/// identity other clients and relays see (`pubkey` in every
/// event); the private key never leaves the owner. Create
/// one with [NostrKeys.generate] for a fresh identity or
/// [NostrKeys.fromPrivateKey] to restore a stored one, and
/// sign with [sign].
class NostrKeys {
  /// Builds the pair directly from the two hex strings,
  /// without deriving or checking anything. Prefer
  /// [NostrKeys.generate] or [NostrKeys.fromPrivateKey],
  /// which guarantee the two halves match.
  NostrKeys(this.privateKey, this.publicKey);

  /// Private key: 32 bytes as 64 lowercase hex characters.
  /// Adjusted so the public point has even y (BIP-340), so
  /// it may be the negation of the secret originally drawn
  /// or supplied; it always matches [publicKey].
  final String privateKey; // hex 32 bytes

  /// Public key: the x coordinate only, 32 bytes as 64
  /// lowercase hex characters. This is the `pubkey` that
  /// goes into every signed event.
  final String publicKey; // hex 32 bytes x-only

  /// Generates a fresh key pair from a secure random
  /// source, retrying until the secret is in range. The
  /// private key is adjusted to even y (BIP-340), so the
  /// pair is ready to sign.
  factory NostrKeys.generate() {
    final rnd = Random.secure();
    while (true) {
      final bytes = Uint8List.fromList(
        List.generate(32, (_) => rnd.nextInt(256)),
      );
      final d = toInt(bytes);
      if (d == BigInt.zero || d >= n) continue;
      final point = multiply(d, generator)!;
      final effectiveD = point.$2.isOdd ? n - d : d;
      return NostrKeys(
        bytesToHex(toBytes(effectiveD)),
        bytesToHex(toBytes(point.$1)),
      );
    }
  }

  /// Rebuilds the pair from a stored private key in hex:
  /// derives the x-only public key and adjusts the private
  /// key to even y (BIP-340), exactly like
  /// [NostrKeys.generate]. The
  /// stored [privateKey] may therefore differ from the input
  /// (its negation) while naming the same identity.
  /// Throws a [FormatException] unless the input is 64
  /// lowercase hex characters naming a secret in range.
  factory NostrKeys.fromPrivateKey(String privateKeyHex) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(privateKeyHex)) {
      throw FormatException('clave privada: se esperan 64 hex en minúscula');
    }
    final d = toInt(hexToBytes(privateKeyHex));
    if (d == BigInt.zero || d >= n) {
      throw FormatException('clave privada fuera de rango');
    }
    final point = multiply(d, generator)!;
    final effectiveD = point.$2.isOdd ? n - d : d;
    return NostrKeys(
      bytesToHex(toBytes(effectiveD)),
      bytesToHex(toBytes(point.$1)),
    );
  }

  /// BIP-340 Schnorr signature over a 32-byte message (in
  /// Nostr, the event id), returned as 128 lowercase hex
  /// characters. [aux] is the 32-byte auxiliary randomness
  /// BIP-340 mixes into the nonce; leave it null in real
  /// use so it is drawn securely at random, and pass it
  /// only to reproduce the official test vectors. Signing
  /// the same message twice therefore yields different,
  /// equally valid signatures.
  String sign(List<int> message32, {List<int>? aux}) {
    if (aux != null && aux.length != 32) {
      throw ArgumentError('aux_rand BIP-340 de 32 bytes');
    }
    final d = toInt(hexToBytes(privateKey));
    final pub = hexToBytes(publicKey);
    aux ??= Uint8List.fromList(
      List.generate(32, (_) => Random.secure().nextInt(256)),
    );
    // libsecp256k1 in C when bundled and allowed; the
    // private key is adjusted to even y already, which is
    // exactly the keypair the C signer derives, so the
    // signature is the BIP-340 one for [publicKey].
    if (RelayConfig.current.nativeSecp256k1) {
      final native = nativeSignSignature(
        hexToBytes(privateKey),
        message32,
        aux,
      );
      if (native != null) return bytesToHex(native);
    }
    final t = toBytes(d ^ toInt(taggedHash('BIP0340/aux', [aux])));
    final k0 = toInt(taggedHash('BIP0340/nonce', [t, pub, message32])) % n;
    if (k0 == BigInt.zero) throw StateError('nonce cero, reintentar');
    final r = multiply(k0, generator)!;
    final k = r.$2.isOdd ? n - k0 : k0;
    final e =
        toInt(
          taggedHash('BIP0340/challenge', [toBytes(r.$1), pub, message32]),
        ) %
        n;
    return bytesToHex([...toBytes(r.$1), ...toBytes((k + e * d) % n)]);
  }
}
