/// NIP-49 (`ncryptsec`) contra el vector oficial de
/// referencia/nips/49.md, el ejemplo de normalización NFKC de
/// la spec, un cifrado determinista cruzado con el banco
/// Python (banco/nip49.py, misma sal/nonce) y rechazos. Es
/// librería de cliente; el relay no ve clave ni contraseña.
import 'dart:convert';

import 'package:ndart/bech32.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/nip49.dart';
import 'package:ndart/normalizacion_nfkc.dart';
import 'package:ndart/scrypt.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  const vector =
      'ncryptsec1qgg9947rlpvqu76pj5ecreduf9jxhselq2nae2kghhvd5g7dgjtcxfqtd67'
      'p9m0w57lspw8gsq6yphnm8623nsl8xn9j4jdzz84zm3frztj3z7s35vpzmqf6ksu8r89'
      'qk5z2zxfmu5gv8th8wclt0h4p';
  final sec = List.generate(32, (i) => i + 1);

  test('vector oficial: descifra con la contraseña de la spec', () {
    final r = descifrarClavePrivadaNip49(vector, 'nostr');
    expect(bytesAHex(r.privateKey),
        '3501454135014541350145413501453fefb02227e449e57cf4d3a3ce05378683');
    expect(r.logN, 16);
    expect(r.seguridad, inInclusiveRange(0, 2));
    expect(() => descifrarClavePrivadaNip49(vector, 'otra'),
        throwsFormatException);
  });

  test('NFKC: ejemplo de la spec y casos de compatibilidad', () {
    // U+212B U+2126 U+1E9B U+0323 -> U+00C5 U+03A9 U+1E69.
    final normalizada = normalizarNfkc('\u212b\u2126\u1e9b\u0323');
    expect(normalizada.runes.toList(), [0x00c5, 0x03a9, 0x1e69]);
    expect(
        utf8.encode(normalizada), [0xc3, 0x85, 0xce, 0xa9, 0xe1, 0xb9, 0xa9]);
    expect(normalizarNfkc('mate'), 'mate');
    expect(normalizarNfkc('\ufb01'), 'fi'); // ligadura ﬁ
    expect(normalizarNfkc('\u2460'), '1'); // ①
    expect(normalizarNfkc('\uff21'), 'A'); // Ａ ancho completo
    expect(normalizarNfkc('e\u0301'), '\u00e9'); // composición
    expect(normalizarNfkc('\u1100\u1161\u11a8'), '\uac01'); // Hangul
  });

  test('scrypt: vectores RFC 7914', () {
    expect(
        bytesAHex(scrypt([], [], logN: 4, r: 1, p: 1, largo: 64)),
        '77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442'
        'fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906');
    expect(
        bytesAHex(scrypt(utf8.encode('password'), utf8.encode('NaCl'),
            logN: 10, r: 8, p: 16, largo: 64)),
        'fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b373162'
        '2eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640');
  });

  test('cifrado determinista igual al banco Python', () {
    final nc = cifrarClavePrivadaNip49(sec, 'mate amargo',
        logN: 10,
        seguridad: 1,
        sal: List.generate(16, (i) => i),
        nonce: List.generate(24, (i) => i));
    expect(
        nc,
        'ncryptsec1qg9qqqgzqvzq2ps8pqys5zcvp58q7qqpqgpsgpgxquyqjzstpsxsur'
        'cszyfpx9q4zctszm9qwkan39g6k0p00wmdj8yyzsv04ml29mwtnhkcvf9ca27cqpd'
        'qk3yzj3kc58ghp788y79pn23kcve0lgth');
    expect(nc.length, 162);
    final r = descifrarClavePrivadaNip49(nc, 'mate amargo');
    expect(r.privateKey, sec);
    expect(r.seguridad, 1);
    expect(r.logN, 10);
  });

  test('ida y vuelta: contraseña unicode cruda y normalizada', () {
    final nc = cifrarClavePrivadaNip49(sec, '\u212b\u2126\u1e9b\u0323',
        logN: 10, seguridad: 0);
    final r = descifrarClavePrivadaNip49(nc, '\u00c5\u03a9\u1e69');
    expect(r.privateKey, sec);
    expect(r.seguridad, 0);
    // Aleatorio: dos cifrados de lo mismo difieren.
    expect(cifrarClavePrivadaNip49(sec, 'x', logN: 10),
        isNot(cifrarClavePrivadaNip49(sec, 'x', logN: 10)));
  });

  test('rechazos: formato, versión, logN inflado, AAD tocado', () {
    final nc = cifrarClavePrivadaNip49(sec, 'mate', logN: 10);
    final (_, carga) = bech32Decode(nc);
    String conCarga(List<int> c) => bech32Encode('ncryptsec', c);
    expect(() => descifrarClavePrivadaNip49('nsec1qqqq', 'mate'),
        throwsFormatException);
    expect(
        () => descifrarClavePrivadaNip49(
            conCarga([3, ...carga.sublist(1)]), 'mate'),
        throwsFormatException);
    // logN=22 pediría 4 GiB: se rechaza antes de derivar.
    expect(
        () => descifrarClavePrivadaNip49(
            conCarga([2, 22, ...carga.sublist(2)]), 'mate'),
        throwsFormatException);
    // Byte de seguridad tocado: el AAD ya no coincide con el tag.
    final tocada = [...carga];
    tocada[42] = tocada[42] == 0 ? 1 : 0;
    expect(() => descifrarClavePrivadaNip49(conCarga(tocada), 'mate'),
        throwsFormatException);
    expect(() => cifrarClavePrivadaNip49(sec.sublist(1), 'mate'),
        throwsArgumentError);
    expect(() => cifrarClavePrivadaNip49(sec, 'mate', logN: 21),
        throwsArgumentError);
    expect(() => cifrarClavePrivadaNip49(sec, 'mate', seguridad: 3),
        throwsArgumentError);
  });

  test('NIP-11 declara 49', () async {
    final t = await levantar();
    expect((await t.info11())['supported_nips'], contains(49));
    await t.cerrar();
  });
}
