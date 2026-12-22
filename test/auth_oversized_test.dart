// Oversized NIP-42 AUTH is rejected before hashing: the legitimate one
// has empty content and relay/challenge tags, and a 110 KB one
// cost serialize + SHA-256 on the main thread per
// attempt (banco/bench_auth_grande.py). The cap covers content,
// oversized tag elements and tag count; normal AUTH
// still authenticates.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/authentication.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/limits.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('authTooLarge bounds content, tags and elements', () {
    expect(
      authTooLarge('', [
        ['relay', 'ws://127.0.0.1'],
        ['challenge', 'a' * 64],
      ]),
      isFalse,
    );
    expect(authTooLarge('x' * (maxAuthSize + 1), const []), isTrue);
    expect(
      authTooLarge('', [
        ['x', 'y' * (maxAuthSize + 1)],
      ]),
      isTrue,
    );
    expect(
      authTooLarge('', [
        for (var i = 0; i <= maxTagsAuth; i++) ['t$i', 'v'],
      ]),
      isTrue,
    );
    // A single tag with endless empty elements is also cut.
    expect(
      authTooLarge('', [
        ['x', for (var i = 0; i <= maxAuthTagElements; i++) ''],
      ]),
      isTrue,
    );
  });

  test(
    'oversized AUTH over WS is rejected and the normal one authenticates',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_auth_oversized');
      final store = SqliteStore.open('${dir.path}/relay.db');
      final relay = RelayNostr(store);
      await relay.listen(port: 0);
      final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
      final client = WsClient(ws);
      final ana = NostrKeys.generate();

      client.send([
        'REQ',
        'dm',
        {
          'kinds': [1059],
        },
      ]);
      final challenge = (await client.next())[1] as String;
      await client.next(); // CLOSED

      Event auth(String content, List<List<String>> extra) => Event.create(
        ana,
        kind: 22242,
        content: content,
        tags: [
          ['relay', 'ws://127.0.0.1'],
          ['challenge', challenge],
          ...extra,
        ],
      );

      // 20 KB content with correct challenge: OK false.
      client.send(['AUTH', auth('x' * 20000, const []).toJson()]);
      var ok = await client.next();
      expect(ok[0], 'OK', reason: '$ok');
      expect(ok[2], isFalse, reason: '$ok');
      expect(ok[3], contains('demasiado grande'), reason: '$ok');

      // Oversized extra tag: OK false too.
      client.send([
        'AUTH',
        auth('', [
          ['x', 'y' * 20000],
        ]).toJson(),
      ]);
      ok = await client.next();
      expect(ok[2], isFalse, reason: '$ok');
      expect(ok[3], contains('demasiado grande'), reason: '$ok');

      // The legitimate one authenticates.
      client.send(['AUTH', auth('', const []).toJson()]);
      ok = await client.next();
      expect(ok[2], isTrue, reason: '$ok');

      // And the library rejects it without WS too.
      expect(
        authReasonWithoutSignature(auth('x' * 20000, const []), challenge),
        contains('demasiado grande'),
      );

      await ws.close();
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    },
  );
}
