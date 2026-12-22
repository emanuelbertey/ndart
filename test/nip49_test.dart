// NIP-49 (`ncryptsec`) against the official vector from
// referencia/nips/49.md, the spec NFKC normalization example,
// a deterministic encryption crossed with the Python bench
// (banco/nip49.py, same salt/nonce) and rejections. It is a client
// library; the relay sees neither key nor password.
import 'dart:convert';

import 'package:ndart/bech32.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/nip49.dart';
import 'package:ndart/nfkc_normalization.dart';
import 'package:ndart/scrypt.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  const vector =
      'ncryptsec1qgg9947rlpvqu76pj5ecreduf9jxhselq2nae2kghhvd5g7dgjtcxfqtd67'
      'p9m0w57lspw8gsq6yphnm8623nsl8xn9j4jdzz84zm3frztj3z7s35vpzmqf6ksu8r89'
      'qk5z2zxfmu5gv8th8wclt0h4p';
  final sec = List.generate(32, (i) => i + 1);

  test('official vector: decrypts with the spec password', () {
    final r = decryptPrivateKeyNip49(vector, 'nostr');
    expect(
      bytesToHex(r.privateKey),
      '3501454135014541350145413501453fefb02227e449e57cf4d3a3ce05378683',
    );
    expect(r.logN, 16);
    expect(r.security, inInclusiveRange(0, 2));
    expect(() => decryptPrivateKeyNip49(vector, 'otra'), throwsFormatException);
  });

  test('NFKC: spec example and compatibility cases', () {
    // U+212B U+2126 U+1E9B U+0323 -> U+00C5 U+03A9 U+1E69.
    final normalized = normalizeNfkc('\u212b\u2126\u1e9b\u0323');
    expect(normalized.runes.toList(), [0x00c5, 0x03a9, 0x1e69]);
    expect(utf8.encode(normalized), [0xc3, 0x85, 0xce, 0xa9, 0xe1, 0xb9, 0xa9]);
    expect(normalizeNfkc('mate'), 'mate');
    expect(normalizeNfkc('\ufb01'), 'fi'); // ﬁ ligature
    expect(normalizeNfkc('\u2460'), '1'); // ①
    expect(normalizeNfkc('\uff21'), 'A'); // Ａ full width
    expect(normalizeNfkc('e\u0301'), '\u00e9'); // composition
    expect(normalizeNfkc('\u1100\u1161\u11a8'), '\uac01'); // Hangul
  });

  test('scrypt: RFC 7914 vectors', () {
    expect(
      bytesToHex(scrypt([], [], logN: 4, r: 1, p: 1, length: 64)),
      '77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442'
      'fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906',
    );
    expect(
      bytesToHex(
        scrypt(
          utf8.encode('password'),
          utf8.encode('NaCl'),
          logN: 10,
          r: 8,
          p: 16,
          length: 64,
        ),
      ),
      'fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b373162'
      '2eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640',
    );
  });

  test('deterministic encryption equal to the Python bench', () {
    final nc = encryptPrivateKeyNip49(
      sec,
      'mate amargo',
      logN: 10,
      security: 1,
      salt: List.generate(16, (i) => i),
      nonce: List.generate(24, (i) => i),
    );
    expect(
      nc,
      'ncryptsec1qg9qqqgzqvzq2ps8pqys5zcvp58q7qqpqgpsgpgxquyqjzstpsxsur'
      'cszyfpx9q4zctszm9qwkan39g6k0p00wmdj8yyzsv04ml29mwtnhkcvf9ca27cqpd'
      'qk3yzj3kc58ghp788y79pn23kcve0lgth',
    );
    expect(nc.length, 162);
    final r = decryptPrivateKeyNip49(nc, 'mate amargo');
    expect(r.privateKey, sec);
    expect(r.security, 1);
    expect(r.logN, 10);
  });

  test('round trip: raw and normalized unicode password', () {
    final nc = encryptPrivateKeyNip49(
      sec,
      '\u212b\u2126\u1e9b\u0323',
      logN: 10,
      security: 0,
    );
    final r = decryptPrivateKeyNip49(nc, '\u00c5\u03a9\u1e69');
    expect(r.privateKey, sec);
    expect(r.security, 0);
    // Random: two encryptions of the same differ.
    expect(
      encryptPrivateKeyNip49(sec, 'x', logN: 10),
      isNot(encryptPrivateKeyNip49(sec, 'x', logN: 10)),
    );
  });

  test('rejections: format, version, inflated logN, tampered AAD', () {
    final nc = encryptPrivateKeyNip49(sec, 'mate', logN: 10);
    final (_, load) = bech32Decode(nc);
    String withLoad(List<int> c) => bech32Encode('ncryptsec', c);
    expect(
      () => decryptPrivateKeyNip49('nsec1qqqq', 'mate'),
      throwsFormatException,
    );
    expect(
      () => decryptPrivateKeyNip49(withLoad([3, ...load.sublist(1)]), 'mate'),
      throwsFormatException,
    );
    // logN=22 would ask 4 GiB: rejected before deriving.
    expect(
      () =>
          decryptPrivateKeyNip49(withLoad([2, 22, ...load.sublist(2)]), 'mate'),
      throwsFormatException,
    );
    // Tampered security byte: the AAD no longer matches the tag.
    final tampered = [...load];
    tampered[42] = tampered[42] == 0 ? 1 : 0;
    expect(
      () => decryptPrivateKeyNip49(withLoad(tampered), 'mate'),
      throwsFormatException,
    );
    expect(
      () => encryptPrivateKeyNip49(sec.sublist(1), 'mate'),
      throwsArgumentError,
    );
    expect(
      () => encryptPrivateKeyNip49(sec, 'mate', logN: 21),
      throwsArgumentError,
    );
    expect(
      () => encryptPrivateKeyNip49(sec, 'mate', security: 3),
      throwsArgumentError,
    );
  });

  test('NIP-11 declares 49', () async {
    final t = await start();
    expect((await t.info11())['supported_nips'], contains(49));
    await t.close();
  });
}
