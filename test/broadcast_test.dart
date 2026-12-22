// Broadcast: the bytes per subId (prefix + event encoded
// once, lib/broadcast.dart) must be identical to the old
// utf8.encode(jsonEncode(['EVENT', subId, event.toJson()]))
// with escapes and unicode, and the same subId reuses
// the same cached bytes (shared across connections,
// without re-encoding per subscriber).
import 'dart:convert';

import 'package:ndart/broadcast.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

void main() {
  final event = Event(
    id: 'a' * 64,
    pubkey: 'b' * 64,
    createdAt: 1700000000,
    kind: 1,
    tags: [
      ['t', 'tema "con" comillas'],
      ['p', 'c' * 64],
    ],
    content: 'ñandú 漢字 🎉\n"escape" \\ barra',
    sig: '0' * 128,
  );

  test('bytes identical to utf8.encode(whole jsonEncode), per subId', () {
    final texts = EventTexts(event);
    for (final sub in ['sub-1', 'con "comillas"', 'áé-漢', '']) {
      final expected = utf8.encode(jsonEncode(['EVENT', sub, event.toJson()]));
      expect(texts.bytesFor(sub), expected);
    }
  });

  test('toJsonBytes identical to utf8.encode(jsonEncode(toJson()))', () {
    // Controls without short escape (\u00XX), DEL, lone
    // surrogates (\udXXX, like jsonEncode) and valid pairs.
    for (final content in [
      '',
      '\u0001\u001f\u007f',
      '\ud800 suelto',
      'suelto \udfff',
      '\ud800\udc00 par',
      'x' * 5000,
    ]) {
      final e = Event(
        id: 'a' * 64,
        pubkey: 'b' * 64,
        createdAt: -5,
        kind: 1,
        tags: [
          ['t', content],
          <String>[],
        ],
        content: content,
        sig: '0' * 128,
      );
      expect(
        e.toJsonBytes(),
        utf8.encode(jsonEncode(e.toJson())),
        reason: content.codeUnits.take(10).toString(),
      );
    }
  });

  test('tagsJson identical to jsonEncode(tags)', () {
    for (final tags in <List<List<String>>>[
      [],
      [
        ['e', 'a' * 64, 'wss://relay.example.com', 'root'],
        ['p', 'b' * 64],
      ],
      [
        ['t', 'comillas " barra \\ salto\n tab\t'],
        ['x', '\u0001\u001f\u007f'],
        ['y', '\ud800 suelto y \udfff'],
        ['z', '\ud800\udc00 par ñandú 漢字 🎉'],
        <String>[],
        ['largo', 'x' * 5000],
      ],
    ]) {
      final e = Event(
        id: 'a' * 64,
        pubkey: 'b' * 64,
        createdAt: 1700000000,
        kind: 1,
        tags: tags,
        content: '',
        sig: '0' * 128,
      );
      expect(e.tagsJson(), jsonEncode(tags));
    }
  });

  test('prefix and assembly identical to the reference, odd subIds', () {
    for (final sub in [
      '',
      'sub-1',
      '550e8400-e29b-41d4-a716-000000000000',
      'con "comillas" y \\ barra',
      'salto\ntab\tctrl\u0001\u001f',
      'del\u007f',
      'áé-漢-🎉',
      '\ud800 suelto',
      'suelto \udfff',
      'x' * 64,
    ]) {
      final prefix = subscriptionEventPrefix(sub);
      expect(
        prefix,
        utf8.encode('["EVENT",${jsonEncode(sub)},'),
        reason: sub.codeUnits.take(10).toString(),
      );
      final eventBytes = event.toJsonBytes();
      expect(
        assembleEventMessage(prefix, eventBytes),
        utf8.encode(jsonEncode(['EVENT', sub, event.toJson()])),
        reason: sub.codeUnits.take(10).toString(),
      );
    }
  });

  test('jsonArrayBytes identical to utf8.encode(jsonEncode), or null', () {
    // Session.send control responses: strings,
    // bool, int, null and nested lists (EOSE hints).
    for (final message in <List<dynamic>>[
      ['OK', 'a' * 64, true, ''],
      ['OK', 'a' * 64, false, 'invalid: ñandú 漢字 🎉 "x" \\ \n'],
      ['EOSE', 'sub-1'],
      [
        'EOSE',
        'sub-1',
        ['more', 'auth'],
      ],
      ['NOTICE', 'ctrl\u0001\u001f del\u007f'],
      ['AUTH', '\ud800 suelto y \udfff'],
      ['NEG-ERR', 'sub', 'error', 1000],
      ['NEG-MSG', 'sub', 'cd' * 2048],
      ['X', -5, 0, null, true, false, <dynamic>[]],
      <dynamic>[],
    ]) {
      expect(
        jsonArrayBytes(message),
        utf8.encode(jsonEncode(message)),
        reason: message.firstOrNull.toString(),
      );
    }
    // What is not flat returns null and Session.send falls back to the
    // old jsonEncode: the COUNT/EVENT map, a double
    // and a too-deep or cyclic list.
    expect(
      jsonArrayBytes([
        'COUNT',
        'q1',
        {'count': 42, 'approximate': false},
      ]),
      isNull,
    );
    expect(jsonArrayBytes(['EVENT', 'sub', event.toJson()]), isNull);
    expect(jsonArrayBytes(['X', 1.5]), isNull);
    var nested = <dynamic>['fondo'];
    for (var i = 0; i < 20; i++) {
      nested = [nested];
    }
    expect(jsonArrayBytes(nested), isNull);
    final cyclic = <dynamic>['OK'];
    cyclic.add(cyclic);
    expect(jsonArrayBytes(cyclic), isNull);
  });

  test('same subId reuses the same cached bytes', () {
    final texts = EventTexts(event);
    expect(identical(texts.bytesFor('x'), texts.bytesFor('x')), isTrue);
    expect(identical(texts.bytesFor('x'), texts.bytesFor('y')), isFalse);
  });
}
