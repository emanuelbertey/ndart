// Deeply nested JSON: ~60,000 levels fit in 128 KiB and
// jsonDecode materializes them on the main thread (~30 ms per
// message, banco/bench_json_profundo.py). Rejected before
// parsing, without counting brackets inside strings: the content
// of a note with [[[[...]]]] is legitimate text. JSON
// embedded in the content of a kind that parses it (kind 0,
// repost) travels as a string and the outer scan does not see it:
// ~19 ms of decode per signed event before rejecting it
// (banco/bench_contenido_profundo.py), so validators
// decode with boundedJsonDecode.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/limits.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('jsonTooDeep: exact cap and strings do not count', () {
    String nested(int n) => '[' * n + ']' * n;
    expect(jsonTooDeep(nested(maxJsonDepth)), isFalse);
    expect(jsonTooDeep(nested(maxJsonDepth + 1)), isTrue);
    expect(jsonTooDeep('[' * 60000 + ']' * 60000), isTrue);
    // Brackets in a string, with escaped quotes and backslashes.
    expect(
      jsonTooDeep(
        jsonEncode([
          'EVENT',
          {'content': '[' * 5000},
        ]),
      ),
      isFalse,
    );
    expect(jsonTooDeep(r'["\"[[[[", {"a": "}]"}]'), isFalse);
    // Extra closers do not go below zero or hide depth.
    expect(jsonTooDeep(']]]]' + nested(maxJsonDepth + 1)), isTrue);
    // Real Nostr messages: EVENT with tags and REQ with filters.
    expect(
      jsonTooDeep(
        jsonEncode([
          'REQ',
          'x',
          {
            'kinds': [1],
            '#e': ['a' * 64],
          },
        ]),
      ),
      isFalse,
    );
  });

  test('jsonTooDeep: same result as the character-by-character scan', () {
    // Reference: the original walk, kept here so the indexOf
    // string skip in limits.dart cannot drift from it.
    bool reference(String text) {
      var depth = 0;
      var inString = false;
      var escaped = false;
      for (var i = 0; i < text.length; i++) {
        final c = text.codeUnitAt(i);
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (c == 0x5C) {
            escaped = true;
          } else if (c == 0x22) {
            inString = false;
          }
        } else if (c == 0x22) {
          inString = true;
        } else if (c == 0x5B || c == 0x7B) {
          if (++depth > maxJsonDepth) return true;
        } else if (c == 0x5D || c == 0x7D) {
          if (depth > 0) depth--;
        }
      }
      return false;
    }

    // Deterministic pseudo-random strings over the alphabet
    // that matters (brackets, quotes, backslashes).
    var seed = 42;
    int next(int m) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed % m;
    }

    const alpha = ['[', ']', '{', '}', '"', '\\', 'a', ':', ',', ' '];
    for (var t = 0; t < 20000; t++) {
      final s = [
        for (var i = 0; i < next(90); i++) alpha[next(alpha.length)],
      ].join();
      expect(jsonTooDeep(s), reference(s), reason: s);
    }
    // Backslash runs before the closing quote, both parities,
    // and an unterminated string swallowing deep brackets.
    for (var bs = 0; bs < 8; bs++) {
      final s = '"${'\\' * bs}"${'[' * (maxJsonDepth + 1)}';
      expect(jsonTooDeep(s), reference(s), reason: '$bs backslashes');
    }
    expect(jsonTooDeep('"sin cerrar ${'[' * 100}'), isFalse);
  });

  test('boundedJsonDecode: same result and FormatException if deep', () {
    expect(boundedJsonDecode('{"a":[1,{"b":"[[["}]}'), {
      'a': [
        1,
        {'b': '[[['},
      ],
    });
    expect(
      () => boundedJsonDecode('[' * 50000 + ']' * 50000),
      throwsFormatException,
    );
    expect(() => boundedJsonDecode('no es json'), throwsFormatException);
  });

  test('deep content in kind 0 rejected without decoding', () async {
    final dir = await Directory.systemTemp.createTemp('relay_deep0');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final keys = NostrKeys.generate();

    final deep = Event.create(
      keys,
      kind: 0,
      content: '[' * 50000 + ']' * 50000,
    );
    client.send(['EVENT', deep.toJson()]);
    final ok = await client.next();
    expect(ok[0], 'OK');
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('metadata kind 0'));

    // Honest profile with normal nesting: gets in anyway.
    final profile = Event.create(
      keys,
      kind: 0,
      content: '{"name":"x","extra":[[[[1]]]]}',
    );
    client.send(['EVENT', profile.toJson()]);
    final okProfile = await client.next();
    expect(okProfile[2], isTrue, reason: '$okProfile');

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('deep message rejected over WS and relay healthy', () async {
    final dir = await Directory.systemTemp.createTemp('relay_deep');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);

    ws.add('[' * 60000 + ']' * 60000);
    final notice = await client.next();
    expect(notice[0], 'NOTICE');
    expect(notice[1], contains('anidado'));

    // Honest note with brackets in content: gets in anyway.
    final keys = NostrKeys.generate();
    final note = Event.create(keys, kind: 1, content: '[' * 5000);
    client.send(['EVENT', note.toJson()]);
    final ok = await client.next();
    expect(ok[0], 'OK');
    expect(ok[2], isTrue, reason: '$ok');

    client.send([
      'REQ',
      'x',
      {
        'kinds': [1],
      },
    ]);
    expect((await client.next())[0], 'EVENT');
    expect((await client.next())[0], 'EOSE');

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
