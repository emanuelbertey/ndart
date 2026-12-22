/// queryTextsWithMore (JSON assembled by SQLite to serve REQ)
/// must give exactly the same events, in the same order and
/// with the same hasMore hint as queryWithMore (Event in Dart),
/// including content with quotes, slashes, line breaks and unicode that
/// json_object has to escape the same as jsonEncode.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

String hexFrom(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('SQL texts == Dart events, escapes included', () async {
    final dir = await Directory.systemTemp.createTemp('req_texts');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    final contents = [
      'simple',
      'comillas "dobles" y \'simples\'',
      'barra invertida \\ y \\n literal',
      'salto\nde línea\ty tab',
      'unicode ñandú 🦙 y control ',
      '{"json": "embebido", "tags": []}',
    ];
    for (var i = 0; i < contents.length; i++) {
      store.save(
        Event(
          id: hexFrom('texto-$i'),
          pubkey: hexFrom('autor-textos'),
          createdAt: 1700000000 + i,
          kind: 1,
          tags: [
            ['t', 'tema"con\\escapes'],
            ['p', hexFrom('autor-textos')],
          ],
          content: contents[i],
          sig: hexFrom('sig-$i') + hexFrom('sig2-$i'),
        ),
      );
    }
    for (final testCase in <List<Map<String, dynamic>>>[
      [
        {
          'kinds': [1],
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 2,
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 2,
        },
        {
          '#t': ['tema"con\\escapes'],
          'limit': 2,
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 0,
        },
      ],
    ]) {
      final filters = [for (final f in testCase) Filter(f)];
      final events = store.queryWithMore(filters);
      final texts = store.queryTextsWithMore(filters);
      expect(texts.hasMore, events.hasMore, reason: '$testCase');
      expect(
        [for (final t in texts.texts) jsonDecode(t)],
        [for (final e in events.events) e.toJson()],
        reason: '$testCase',
      );
      // The handler path: ids first, texts in batches
      // after; same order, same hint, same JSON.
      final byIds = store.queryIdsWithMore(filters);
      expect(byIds.hasMore, events.hasMore, reason: '$testCase');
      expect(byIds.ids, [
        for (final e in events.events) e.id,
      ], reason: '$testCase');
      final batch = store.textsByIds(byIds.ids);
      expect(
        [for (final id in byIds.ids) jsonDecode(batch[id]!)],
        [for (final e in events.events) e.toJson()],
        reason: '$testCase',
      );
      // And in bytes (the REQ handler path): exactly the
      // UTF-8 of the text, escapes and unicode included.
      final batchBytes = store.bytesByIds(byIds.ids);
      expect(batchBytes.keys.toSet(), batch.keys.toSet(), reason: '$testCase');
      for (final id in byIds.ids) {
        expect(
          batchBytes[id],
          utf8.encode(batch[id]!),
          reason: '$testCase $id',
        );
      }
    }
    store.close();
  });
}
