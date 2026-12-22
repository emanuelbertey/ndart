// The `tags` column is decoded directly (array of arrays
// of strings, the only thing tagsJson writes) instead of
// jsonDecode + toString per value; anything without
// exactly that shape falls to the generic path and must
// give — or throw — the same as before.
import 'dart:convert';

import 'package:ndart/event_row.dart';
import 'package:test/test.dart';

List<List<String>> reference(String s) => [
  for (final t in jsonDecode(s) as List)
    [for (final v in t as List) v.toString()],
];

// The old dFromTags: full jsonDecode and first d tag.
String referenceD(String s) {
  for (final t in jsonDecode(s) as List) {
    final tag = t as List;
    if (tag.length >= 2 && tag[0] == 'd') return tag[1] as String;
  }
  return '';
}

void main() {
  test('decodeStoredTags identical to jsonDecode + toString', () {
    final testCases = <List<List<String>>>[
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
    for (final tags in testCases) {
      final s = jsonEncode(tags);
      expect(decodeStoredTags(s), reference(s), reason: s);
      expect(decodeStoredTags(s), tags, reason: s);
    }
    // With JSON spaces and hand-written \u escapes.
    for (final s in [
      ' [["a"] , [ ]] ',
      r'[["\u00f1\ud83d\ude00"]]',
      r'[["a\/b","c\bd\fe"]]',
      '[["a","b"],["c"]]',
      '[[ ]]',
    ]) {
      expect(decodeStoredTags(s), reference(s), reason: s);
    }
  });

  test('what is not an array of strings falls to the generic path', () {
    // Numbers, booleans and null come back as their text, same
    // as with the old toString.
    for (final s in ['[[1,2.5]]', '[[true,null]]', '[["a",3]]']) {
      expect(decodeStoredTags(s), reference(s), reason: s);
    }
    // Invalid JSON or another shape: throws the same as before.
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
      expect(() => reference(s), throwsA(anything), reason: s);
    }
  });

  test('dIdentifierFromStoredTags identical to the old jsonDecode', () {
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
      // What is not an array of strings falls to the generic path:
      // the d before an odd tag is still returned, and a
      // non-string d value throws as before.
      '[[1,2]]',
      '[[true,null]]',
      '[["d","x"],[1]]',
      '[[1],["d","x"]]',
    ]) {
      expect(dIdentifierFromStoredTags(s), referenceD(s), reason: s);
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
      expect(() => referenceD(s), throwsA(anything), reason: s);
    }
  });

  test('storedTagsEqual same as the jsonDecode comparison', () {
    // The old isExactDuplicate comparison.
    bool referenceEqual(String s, List<List<String>> tags) {
      final stored = jsonDecode(s) as List;
      if (stored.length != tags.length) return false;
      for (var i = 0; i < stored.length; i++) {
        final a = stored[i] as List;
        final b = tags[i];
        if (a.length != b.length) return false;
        for (var j = 0; j < a.length; j++) {
          if (a[j] != b[j]) return false;
        }
      }
      return true;
    }

    final note = [
      ['e', 'a' * 64],
      ['p', 'b' * 64],
      ['t', 'bitcoin'],
    ];
    // (stored column, incoming event tags)
    final testCases = <(String, List<List<String>>)>[
      ('[]', []),
      ('[]', note),
      (jsonEncode(note), note),
      (jsonEncode(note), []),
      (
        jsonEncode(note),
        [
          ['e', 'a' * 64],
          ['p', 'b' * 64],
          ['t', 'nostr'],
        ],
      ),
      (
        jsonEncode(note),
        [
          ['e', 'a' * 64],
          ['p', 'b' * 64],
        ],
      ),
      (
        jsonEncode(note),
        [
          ...note,
          ['t', 'extra'],
        ],
      ),
      ('[[]]', [[]]),
      (
        '[["e"]]',
        [
          ['e', 'x'],
        ],
      ),
      (
        '[["e","x","y"]]',
        [
          ['e', 'x'],
        ],
      ),
      // Escapes: the escaped value compares against the raw one.
      (
        r'[["t","con \"comillas\" y \\ barra"],["alt","línea\nnueva"]]',
        [
          ['t', 'con "comillas" y \\ barra'],
          ['alt', 'línea\nnueva'],
        ],
      ),
      (
        r'[["\u0064","x"]]',
        [
          ['d', 'x'],
        ],
      ),
      (
        r'[["d","ñ\ud83d\ude00"]]',
        [
          ['d', 'ñ😀'],
        ],
      ),
      (
        ' [[ "e" , "x" ] , [ ]] ',
        [
          ['e', 'x'],
          [],
        ],
      ),
    ];
    for (final (s, tags) in testCases) {
      expect(storedTagsEqual(s, tags), referenceEqual(s, tags), reason: s);
    }
    // What is not an array of arrays of strings returns null and
    // the caller falls to the generic comparison: a stored
    // number never equals the incoming string, and a malformed
    // tail after a different value is not answered before
    // validating it.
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
      expect(storedTagsEqual(s, note), isNull, reason: s);
    }
  });
}
