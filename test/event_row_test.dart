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

// El dFromTags anterior: jsonDecode completo y primer tag d.
String referenciaD(String s) {
  for (final t in jsonDecode(s) as List) {
    final tag = t as List;
    if (tag.length >= 2 && tag[0] == 'd') return tag[1] as String;
  }
  return '';
}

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

  test('dIdentifierFromStoredTags idéntico al jsonDecode anterior', () {
    for (final s in [
      '[]',
      '[[]]',
      '[[ ]]',
      '[["d","mi-articulo"],["t","bitcoin"]]',
      '[["t","bitcoin"],["d","tarde"]]',
      '[["t","bitcoin"]]',
      '[["d"]]',
      '[["d",""]]',
      '[["d","a"],["d","b"]]',
      '[["dd","x"],["d","y"]]',
      '[["d","x","extra"]]',
      ' [["d" , "x"] , [ ]] ',
      r'[["\u0064","escapado"]]',
      r'[["d","ñ\ud83d\ude00"]]',
      r'[["t","con \"comillas\""],["d","línea\nnueva"]]',
      // Lo que no es array de strings cae al camino genérico:
      // el d anterior a un tag raro igual se devuelve, y un
      // valor d no-string lanza como antes.
      '[[1,2]]',
      '[[true,null]]',
      '[["d","x"],[1]]',
      '[[1],["d","x"]]',
    ]) {
      expect(dIdentifierFromStoredTags(s), referenciaD(s), reason: s);
    }
    for (final s in [
      '[["d",5]]',
      '[["d","x"],]',
      r'[["d","a\x"]]',
      r'[["t","a\x"],["d","x"]]',
      r'[["d","x"],["t","a\x"]]',
      '[["d","a\tb"]]',
      '[]x',
      '[["d","x"]',
      'null',
      '',
    ]) {
      expect(() => dIdentifierFromStoredTags(s), throwsA(anything), reason: s);
      expect(() => referenciaD(s), throwsA(anything), reason: s);
    }
  });

  test('storedTagsEqual igual que la comparación con jsonDecode', () {
    // La comparación anterior de isExactDuplicate.
    bool referenciaIgual(String s, List<List<String>> tags) {
      final guardados = jsonDecode(s) as List;
      if (guardados.length != tags.length) return false;
      for (var i = 0; i < guardados.length; i++) {
        final a = guardados[i] as List;
        final b = tags[i];
        if (a.length != b.length) return false;
        for (var j = 0; j < a.length; j++) {
          if (a[j] != b[j]) return false;
        }
      }
      return true;
    }

    final nota = [
      ['e', 'a' * 64],
      ['p', 'b' * 64],
      ['t', 'bitcoin'],
    ];
    // (columna guardada, tags del evento entrante)
    final casos = <(String, List<List<String>>)>[
      ('[]', []),
      ('[]', nota),
      (jsonEncode(nota), nota),
      (jsonEncode(nota), []),
      (
        jsonEncode(nota),
        [
          ['e', 'a' * 64],
          ['p', 'b' * 64],
          ['t', 'nostr'],
        ]
      ),
      (
        jsonEncode(nota),
        [
          ['e', 'a' * 64],
          ['p', 'b' * 64],
        ]
      ),
      (
        jsonEncode(nota),
        [
          ...nota,
          ['t', 'extra'],
        ]
      ),
      ('[[]]', [[]]),
      (
        '[["e"]]',
        [
          ['e', 'x']
        ]
      ),
      (
        '[["e","x","y"]]',
        [
          ['e', 'x']
        ]
      ),
      // Escapes: el valor escapado compara contra el crudo.
      (
        r'[["t","con \"comillas\" y \\ barra"],["alt","línea\nnueva"]]',
        [
          ['t', 'con "comillas" y \\ barra'],
          ['alt', 'línea\nnueva'],
        ]
      ),
      (
        r'[["\u0064","x"]]',
        [
          ['d', 'x']
        ]
      ),
      (
        r'[["d","ñ\ud83d\ude00"]]',
        [
          ['d', 'ñ😀']
        ]
      ),
      (
        ' [[ "e" , "x" ] , [ ]] ',
        [
          ['e', 'x'],
          []
        ]
      ),
    ];
    for (final (s, tags) in casos) {
      expect(storedTagsEqual(s, tags), referenciaIgual(s, tags), reason: s);
    }
    // Lo que no es array de arrays de strings devuelve null y
    // el llamador cae a la comparación genérica: un número
    // guardado nunca iguala al string entrante, y una cola
    // malformada tras un valor distinto no se responde antes
    // de validarla.
    for (final s in [
      '[[1,2]]',
      '[[true,null]]',
      '[["e","x"],[1]]',
      '[["e","distinto"],]',
      r'[["e","a\x"]]',
      '[["e","a\tb"]]',
      '[]x',
      '[["e","x"]',
      'null',
      '',
    ]) {
      expect(storedTagsEqual(s, nota), isNull, reason: s);
    }
  });
}
