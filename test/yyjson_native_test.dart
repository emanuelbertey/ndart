// yyjson EVENT parsing through FFI, cross-checked
// against the Dart parse (jsonDecode + Event.fromJson):
// same fields for clean events, null (Dart decides) for
// everything else. Without the prebuilt binary every
// call must return null and the Dart path stands alone.
import 'dart:convert';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/yyjson_native.dart';
import 'package:test/test.dart';

void main() {
  Event dartParse(String data) =>
      Event.fromJson((jsonDecode(data) as List)[1])!;

  void expectSame(Event a, Event b) {
    expect(a.id, b.id);
    expect(a.pubkey, b.pubkey);
    expect(a.createdAt, b.createdAt);
    expect(a.kind, b.kind);
    expect(a.tags, b.tags);
    expect(a.content, b.content);
    expect(a.sig, b.sig);
  }

  test('clean events: native fields equal Dart fields', () {
    final keys = NostrKeys.fromPrivateKey(
      '0000000000000000000000000000000000000000000000000000000000000003',
    );
    final events = [
      Event.create(keys, kind: 1, content: 'hola "mundo"\nñandú 🦙'),
      Event.create(
        keys,
        kind: 30023,
        content: 'x' * 5000,
        tags: [
          ['d', 'articulo'],
          ['t', 'bitcoin'],
          ['e', 'a' * 64, 'wss://ejemplo.com', 'root'],
          ['emoji', '🦙', 'https://ejemplo.com/llama.png'],
        ],
      ),
      Event.create(keys, kind: 7, content: '+', tags: []),
    ];
    for (final event in events) {
      final data = jsonEncode(['EVENT', event.toJson()]);
      final native = nativeParseEventMessage(data);
      if (nativeJsonAvailable) {
        expect(native, isNotNull);
        expectSame(native!, dartParse(data));
        expectSame(native, event);
      } else {
        expect(native, isNull);
      }
    }
    // Escaped unicode, extra unknown field, spaced JSON.
    final event = events.first;
    final spaced =
        '[ "EVENT" , { "id" : "${event.id}" , '
        '"pubkey" : "${event.pubkey}" , "created_at" : ${event.createdAt} , '
        '"kind" : 1 , "tags" : [] , "content" : "caf\\u00e9 \\ud83e\\udd99" , '
        '"sig" : "${event.sig}" , "extra" : {"nested" : [1, 2]} } ]';
    final native = nativeParseEventMessage(spaced);
    if (nativeJsonAvailable) {
      expect(native, isNotNull);
      expectSame(native!, dartParse(spaced));
      expect(native.content, 'café 🦙');
    } else {
      expect(native, isNull);
    }
  });

  test('anything not clean: null, Dart decides', () {
    final keys = NostrKeys.fromPrivateKey(
      '0000000000000000000000000000000000000000000000000000000000000003',
    );
    final event = Event.create(keys, kind: 1, content: 'hola');
    final good = event.toJson();
    final cases = <String>[
      jsonEncode([
        'REQ',
        'sub',
        {
          'kinds': [1],
        },
      ]),
      'not json',
      '["EVENT"]',
      '["EVENT", 42]',
      jsonEncode([
        'EVENT',
        {...good, 'kind': '1'},
      ]),
      jsonEncode([
        'EVENT',
        {...good, 'created_at': 1.5},
      ]),
      jsonEncode([
        'EVENT',
        {
          ...good,
          'tags': [
            ['e', 7],
          ],
        },
      ]),
      jsonEncode([
        'EVENT',
        {...good}..remove('sig'),
      ]),
      // Duplicate known key: Dart jsonDecode keeps the
      // last; the C shim refuses and Dart decides.
      '["EVENT",{"id":"${event.id}","id":"${event.id}",'
          '"pubkey":"${event.pubkey}","created_at":${event.createdAt},'
          '"kind":1,"tags":[],"content":"hola","sig":"${event.sig}"}]',
      // Lone surrogate escape: Dart keeps the code unit;
      // yyjson rejects, Dart decides.
      '["EVENT",{"id":"${event.id}","pubkey":"${event.pubkey}",'
          '"created_at":${event.createdAt},"kind":1,"tags":[],'
          '"content":"\\ud800","sig":"${event.sig}"}]',
    ];
    for (final data in cases) {
      expect(nativeParseEventMessage(data), isNull, reason: data);
    }
  });
}
