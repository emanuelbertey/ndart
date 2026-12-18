// La columna `tags` se decodifica directo (array de arrays
// de strings, lo único que escribe tagsJson) en vez de
// jsonDecode + toString por valor; todo lo que no tiene
// exactamente esa forma cae al camino genérico y tiene que
// dar — o lanzar — lo mismo que antes.
import 'dart:convert';

import 'package:ndart/event_row.dart';
import 'package:test/test.dart';

List<List<String>> referencia(String s) => [
      for (final t in jsonDecode(s) as List)
        [for (final v in t as List) v.toString()],
    ];

void main() {
  test('decodeStoredTags idéntico a jsonDecode + toString', () {
    final casos = <List<List<String>>>[
      [],
      [[]],
      [
        ['e', 'a' * 64],
        ['p', 'b' * 64],
        ['t', 'bitcoin'],
      ],
      [
        ['t', 'con "comillas" y \\ barra'],
        ['alt', 'línea\nnueva\t😀'],
        ['x', '\u0001\u001f\u007f'],
        ['y', '\ud800 suelto'],
        ['z', 'suelto \udfff'],
        ['w', '\ud800\udc00 par'],
        ['u', 'ñandú 漢字'],
        ['', ''],
      ],
      [
        for (var i = 0; i < 50; i++) ['e', '$i'.padLeft(64, '0')],
      ],
    ];
    for (final tags in casos) {
      final s = jsonEncode(tags);
      expect(decodeStoredTags(s), referencia(s), reason: s);
      expect(decodeStoredTags(s), tags, reason: s);
    }
    // Con espacios JSON y escapes \u escritos a mano.
    for (final s in [
      ' [["a"] , [ ]] ',
      r'[["\u00f1\ud83d\ude00"]]',
      r'[["a\/b","c\bd\fe"]]',
      '[["a","b"],["c"]]',
      '[[ ]]',
    ]) {
      expect(decodeStoredTags(s), referencia(s), reason: s);
    }
  });

  test('lo que no es array de strings cae al camino genérico', () {
    // Números, booleanos y null vuelven como su texto, igual
    // que con el toString de antes.
    for (final s in ['[[1,2.5]]', '[[true,null]]', '[["a",3]]']) {
      expect(decodeStoredTags(s), referencia(s), reason: s);
    }
    // JSON inválido o de otra forma: lanza lo mismo que antes.
    for (final s in [
      '[["a"],]',
      r'[["a\x"]]',
      '[["a\tb"]]',
      '[]x',
      '[["a"]',
      'null',
      '{"a":1}',
      '[1]',
      '',
    ]) {
      expect(() => decodeStoredTags(s), throwsA(anything), reason: s);
      expect(() => referencia(s), throwsA(anything), reason: s);
    }
  });
}
