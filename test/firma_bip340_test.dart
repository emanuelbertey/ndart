/// Firma Schnorr BIP-340 contra los vectores oficiales
/// (bip-0340/test-vectors.csv, índices 0 y 1): derivación de
/// pública, firma exacta con aux_rand fijo y verificación.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/verify.dart';
import 'package:test/test.dart';

void main() {
  // index, secreta, pública, aux_rand, mensaje, firma
  final vectores = [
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

  test('vectores oficiales: pública, firma exacta y verificación', () {
    for (final (secreta, publica, aux, mensaje, firma) in vectores) {
      final claves = NostrKeys.fromPrivateKey(secreta);
      expect(claves.publicKey, publica);
      expect(claves.sign(hexToBytes(mensaje), aux: hexToBytes(aux)), firma);
      expect(verifySignature(publica, hexToBytes(mensaje), firma), isTrue);
      // Mensaje o firma tocados no verifican.
      final mensajeTocado = hexToBytes(mensaje)..[0] ^= 1;
      expect(verifySignature(publica, mensajeTocado, firma), isFalse);
      final firmaTocada =
          '${firma.substring(0, 127)}${firma[127] == '0' ? '1' : '0'}';
      expect(
          verifySignature(publica, hexToBytes(mensaje), firmaTocada), isFalse);
    }
  });

  test('taggedHash coincide con la referencia directa', () {
    // Referencia: sha256(sha256(tag) || sha256(tag) || partes).
    List<int> referencia(String tag, List<List<int>> partes) {
      final tagHash = sha256.convert(utf8.encode(tag)).bytes;
      return sha256.convert([
        ...tagHash,
        ...tagHash,
        for (final parte in partes) ...parte,
      ]).bytes;
    }

    final casos = <(String, List<List<int>>)>[
      ('BIP0340/challenge', [List.filled(32, 7), List.filled(32, 9)]),
      ('BIP0340/aux', [List.filled(32, 0)]),
      ('BIP0340/nonce', []),
      ('', [[]]),
      (
        'otra/etiqueta',
        [
          [1, 2, 3],
          [],
          [255, 0, 128]
        ]
      ),
      // Valores fuera de byte: igual que la referencia.
      (
        'fuera-de-byte',
        [
          [256, -1, 511]
        ]
      ),
    ];
    for (final (tag, partes) in casos) {
      // Dos veces: la segunda pega en el prefijo cacheado.
      expect(taggedHash(tag, partes), referencia(tag, partes));
      expect(taggedHash(tag, partes), referencia(tag, partes));
    }
    // Tocar el resultado no envenena la caché.
    final tocado = taggedHash('BIP0340/challenge', [List.filled(32, 7)])
      ..[0] ^= 0xff;
    expect(
        tocado, isNot(referencia('BIP0340/challenge', [List.filled(32, 7)])));
    expect(taggedHash('BIP0340/challenge', [List.filled(32, 7)]),
        referencia('BIP0340/challenge', [List.filled(32, 7)]));
    // Más etiquetas distintas que el tope de caché: sigue exacto.
    for (var i = 0; i < 40; i++) {
      expect(
          taggedHash('etiqueta-$i', [
            [i]
          ]),
          referencia('etiqueta-$i', [
            [i]
          ]));
    }
  });
}
