// BIP-340 Schnorr signature against the official vectors
// (bip-0340/test-vectors.csv, indexes 0 and 1): public key
// derivation, exact signature with fixed aux_rand and verification.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/verify.dart';
import 'package:test/test.dart';

void main() {
  // index, secret, public, aux_rand, message, signature
  final vectors = [
    (
      '0000000000000000000000000000000000000000000000000000000000000003',
      'f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9',
      '0000000000000000000000000000000000000000000000000000000000000000',
      '0000000000000000000000000000000000000000000000000000000000000000',
      'e907831f80848d1069a5371b402410364bdf1c5f8307b0084c55f1ce2dca8215'
          '25f66a4a85ea8b71e482a74f382d2ce5ebeee8fdb2172f477df4900d310536c0',
    ),
    (
      'b7e151628aed2a6abf7158809cf4f3c762e7160f38b4da56a784d9045190cfef',
      'dff1d77f2a671c5f36183726db2341be58feae1da2deced843240f7b502ba659',
      '0000000000000000000000000000000000000000000000000000000000000001',
      '243f6a8885a308d313198a2e03707344a4093822299f31d0082efa98ec4e6c89',
      '6896bd60eeae296db48a229ff71dfe071bde413e6d43f917dc8dcf8c78de3341'
          '8906d11ac976abccb20b091292bff4ea897efcb639ea871cfa95f6de339e4b0a',
    ),
  ];

  test('official vectors: public key, exact signature and verification', () {
    for (final (secret, public, aux, message, signature) in vectors) {
      final keys = NostrKeys.fromPrivateKey(secret);
      expect(keys.publicKey, public);
      expect(keys.sign(hexToBytes(message), aux: hexToBytes(aux)), signature);
      expect(verifySignature(public, hexToBytes(message), signature), isTrue);
      // Tampered message or signature do not verify.
      final messageTampered = hexToBytes(message)..[0] ^= 1;
      expect(verifySignature(public, messageTampered, signature), isFalse);
      final signatureTampered =
          '${signature.substring(0, 127)}${signature[127] == '0' ? '1' : '0'}';
      expect(
        verifySignature(public, hexToBytes(message), signatureTampered),
        isFalse,
      );
    }
  });

  test('taggedHash matches the direct reference', () {
    // Reference: sha256(sha256(tag) || sha256(tag) || parts).
    List<int> reference(String tag, List<List<int>> parts) {
      final tagHash = sha256.convert(utf8.encode(tag)).bytes;
      return sha256.convert([
        ...tagHash,
        ...tagHash,
        for (final piece in parts) ...piece,
      ]).bytes;
    }

    final testCases = <(String, List<List<int>>)>[
      ('BIP0340/challenge', [List.filled(32, 7), List.filled(32, 9)]),
      ('BIP0340/aux', [List.filled(32, 0)]),
      ('BIP0340/nonce', []),
      ('', [[]]),
      (
        'otra/etiqueta',
        [
          [1, 2, 3],
          [],
          [255, 0, 128],
        ],
      ),
      // Out-of-byte values: same as the reference.
      (
        'fuera-de-byte',
        [
          [256, -1, 511],
        ],
      ),
    ];
    for (final (tag, parts) in testCases) {
      // Twice: the second hits the cached prefix.
      expect(taggedHash(tag, parts), reference(tag, parts));
      expect(taggedHash(tag, parts), reference(tag, parts));
    }
    // Tampering with the result does not poison the cache.
    final tampered = taggedHash('BIP0340/challenge', [List.filled(32, 7)])
      ..[0] ^= 0xff;
    expect(
      tampered,
      isNot(reference('BIP0340/challenge', [List.filled(32, 7)])),
    );
    expect(
      taggedHash('BIP0340/challenge', [List.filled(32, 7)]),
      reference('BIP0340/challenge', [List.filled(32, 7)]),
    );
    // More distinct tags than the cache cap: still exact.
    for (var i = 0; i < 40; i++) {
      expect(
        taggedHash('etiqueta-$i', [
          [i],
        ]),
        reference('etiqueta-$i', [
          [i],
        ]),
      );
    }
  });
}
