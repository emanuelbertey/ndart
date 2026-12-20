/// queryBytesWithMore (ids+bytes in a single query, JSON
/// assembled by concatenation in SQL) must give exactly the
/// same events, in the same order and with the same hasMore
/// hint as queryWithMore (Event in Dart), including
/// content and tags with quotes, slashes, controls and
/// unicode; the private gate and expiration apply
/// the same, and liveIds reflects deletions and expired.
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
  test('bytes in one query == Dart events, gates included', () async {
    final dir = await Directory.systemTemp.createTemp('req_bytes');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    final author = hexFrom('autor-bytes');
    final recipient = hexFrom('destinatario-bytes');
    final contents = [
      'simple',
      'comillas "dobles" y \'simples\'',
      'barra invertida \\ y \\n literal',
      'salto\nde línea\ty tab',
      'unicode ñandú 🦙 y control ',
      '{"json": "embebido", "tags": []}',
    ];
    for (var i = 0; i < contents.length; i++) {
      store.save(Event(
        id: hexFrom('bytes-$i'),
        pubkey: author,
        createdAt: 1700000000 + i,
        kind: 1,
        tags: [
          ['t', 'tema"con\\escapes'],
          ['p', author],
        ],
        content: contents[i],
        sig: hexFrom('sig-$i') + hexFrom('sig2-$i'),
      ));
    }
    // Private gift wrap and expired event: neither is served
    // without AUTH / expired, not through the bytes path either.
    final wrapId = hexFrom('wrap-bytes');
    store.save(Event(
      id: wrapId,
      pubkey: author,
      createdAt: 1700000100,
      kind: 1059,
      tags: [
        ['p', recipient]
      ],
      content: 'secreto',
      sig: hexFrom('sig-wrap') + hexFrom('sig-wrap2'),
    ));
    final expiredId = hexFrom('vencido-bytes');
    store.save(Event(
      id: expiredId,
      pubkey: author,
      createdAt: 1700000200,
      kind: 1,
      tags: [
        ['expiration', '1700000300']
      ],
      content: 'vencido',
      sig: hexFrom('sig-vencido') + hexFrom('sig-vencido2'),
    ));

    for (final testCase in <List<Map<String, dynamic>>>[
      [
        {
          'kinds': [1]
        }
      ],
      [
        {
          'kinds': [1],
          'limit': 2
        }
      ],
      [
        {
          'kinds': [1],
          'limit': 2
        },
        {
          '#t': ['tema"con\\escapes'],
          'limit': 2
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 0
        }
      ],
      [
        {'limit': 100}
      ],
    ]) {
      final filters = [for (final f in testCase) Filter(f)];
      final events = store.queryWithMore(filters);
      final bytes = store.queryBytesWithMore(filters);
      expect(bytes.hasMore, events.hasMore, reason: '$testCase');
      expect([
        for (final e in bytes.events) e.id
      ], [
        for (final e in events.events) e.id
      ], reason: '$testCase');
      expect([
        for (final e in bytes.events) jsonDecode(utf8.decode(e.bytes))
      ], [
        for (final e in events.events) e.toJson()
      ], reason: '$testCase');
      // Without AUTH the wrap does not appear even in the broad one without kinds.
      expect(bytes.events.map((e) => e.id), isNot(contains(wrapId)),
          reason: '$testCase');
      expect(bytes.events.map((e) => e.id), isNot(contains(expiredId)),
          reason: '$testCase');
    }

    // With recipient AUTH, the wrap is served.
    final withAuth = store.queryBytesWithMore([
      Filter({
        'kinds': [1059],
        'limit': 10
      })
    ], authenticated: {
      recipient
    });
    expect([for (final e in withAuth.events) e.id], [wrapId]);
    final withoutAuth = store.queryBytesWithMore([
      Filter({
        'kinds': [1059],
        'limit': 10
      })
    ]);
    expect(withoutAuth.events, isEmpty);

    // liveIds: live yes, expired no, nonexistent no; after
    // deleting the row, neither.
    final liveId = hexFrom('bytes-0');
    expect(store.liveIds([liveId, expiredId, hexFrom('nunca')]), {liveId});
    store.db.execute('DELETE FROM events WHERE id = ?', [liveId]);
    expect(store.liveIds([liveId]), isEmpty);
    expect(store.liveIds(const []), isEmpty);
    store.close();
  });
}
