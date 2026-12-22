// NIP-44 v2 against the official spec vectors
// (referencia/nips/44.md): conversation key, exact
// payload, 6-byte extended prefix and rejections. It is a client
// library; the relay does not encrypt others' DMs.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  // sec1 = 1, sec2 = 2; pub2 = x de 2·G, pub1 = x de G.
  const sec1 =
      '0000000000000000000000000000000000000000000000000000000000000001';
  const sec2 =
      '0000000000000000000000000000000000000000000000000000000000000002';
  const pub1 =
      '79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798';
  const pub2 =
      'c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5';
  const conversationHex =
      'c41c775356fd92eadc63ff5a0dc1da211b268cbea22316767095b2871ea1412d';
  final conversation = hexToBytes(conversationHex);
  final nonceOne = [...List.filled(31, 0), 1];

  test('official symmetric conversation key', () {
    expect(bytesToHex(conversationKeyNip44(sec1, pub2)), conversationHex);
    expect(bytesToHex(conversationKeyNip44(sec2, pub1)), conversationHex);
  });

  test('exact official payload and back', () {
    final payload = encryptNip44('a', conversation, nonce: nonceOne);
    expect(
      payload,
      'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABee0G5VSK0/9YypIObAt'
      'DKfYEAjD35uVkHyB0F4DwrcNaCXlCWZKaArsGrY6M9wnuTMxWfp1RTN9Xga8no'
      '+kF5Vsb',
    );
    expect(decryptNip44(payload, conversation), 'a');
  });

  test('round trip between two keys, unicode and padding edges', () {
    for (final text in [
      'hola, ¿tomamos mate? 🧉',
      'x' * 32,
      'x' * 33,
      'x' * 255,
      'x' * 256,
      'x' * 257,
      'x' * 1000,
    ]) {
      final payload = encryptForNip44(text, sec1, pub2);
      expect(decryptFromNip44(payload, sec2, pub1), text);
    }
    // Random nonce: two encryptions of the same text differ.
    expect(
      encryptForNip44('hola', sec1, pub2),
      isNot(encryptForNip44('hola', sec1, pub2)),
    );
  });

  test('padding length per the spec', () {
    expect(paddedLengthNip44(1), 32);
    expect(paddedLengthNip44(32), 32);
    expect(paddedLengthNip44(33), 64);
    expect(paddedLengthNip44(256), 256);
    expect(paddedLengthNip44(257), 320);
    expect(paddedLengthNip44(65535), 65536);
    expect(paddedLengthNip44(65536), 65536);
    expect(paddedLengthNip44(65537), 81920);
  });

  test('extended prefix: sha256 of the official payload', () {
    // Spec table: repeated 'a', same conversation and nonce.
    final testCases = {
      65535: '6d8c2810d1e870fbaa1f0a0937126cca837a15f9260e27060c331d70a3c0bc84',
      65536: 'b7b4edb36ba92e267d322d56d9aebc22e7fa96ff52e3c12adc07f07a43cbc616',
      65537: 'eeb7c7c5373894ea2c1547cfd3ccb15d5a0b2d619da852e5c79df792dcc9e435',
    };
    for (final testCase in testCases.entries) {
      final text = 'a' * testCase.key;
      final payload = encryptNip44(text, conversation, nonce: nonceOne);
      expect(
        sha256.convert(utf8.encode(payload)).toString(),
        testCase.value,
        reason: 'length ${testCase.key}',
      );
      expect(decryptNip44(payload, conversation), text);
    }
  });

  test('rejections: empty, version, MAC, key and invalid pubkey', () {
    expect(() => encryptNip44('', conversation), throwsArgumentError);
    expect(
      () => decryptNip44('#loquesea', conversation),
      throwsFormatException,
    );
    expect(() => decryptNip44('Ag==', conversation), throwsFormatException);
    final payload = encryptNip44('secreto', conversation);
    final raw = base64.decode(payload);
    raw[40] ^= 1; // tampering with the ciphertext breaks the MAC
    expect(
      () => decryptNip44(base64.encode(raw), conversation),
      throwsFormatException,
    );
    final other = conversationKeyNip44(sec1, pub1);
    expect(() => decryptNip44(payload, other), throwsFormatException);
    final versionBad = base64.decode(payload)..[0] = 3;
    expect(
      () => decryptNip44(base64.encode(versionBad), conversation),
      throwsFormatException,
    );
    expect(
      () => conversationKeyNip44(
        sec1,
        'ffffffffffffffffffffffffffffffffffffffffffffffffffffffff'
        'ffffffff',
      ),
      throwsFormatException,
    );
    expect(
      () => conversationKeyNip44(
        '00000000000000000000000000000000000000000000000000000000'
        '00000000',
        pub2,
      ),
      throwsFormatException,
    );
  });

  test('NIP-11 declares 44', () async {
    final t = await start();
    expect((await t.info11())['supported_nips'], contains(44));
    await t.close();
  });
}
