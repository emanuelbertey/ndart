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
      store.save(
        Event(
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
        ),
      );
    }
    // Private gift wrap and expired event: neither is served
    // without AUTH / expired, not through the bytes path either.
    final wrapId = hexFrom('wrap-bytes');
    store.save(
      Event(
        id: wrapId,
        pubkey: author,
        createdAt: 1700000100,
        kind: 1059,
        tags: [
          ['p', recipient],
        ],
        content: 'secreto',
        sig: hexFrom('sig-wrap') + hexFrom('sig-wrap2'),
      ),
    );
    final expiredId = hexFrom('vencido-bytes');
    store.save(
      Event(
        id: expiredId,
        pubkey: author,
        createdAt: 1700000200,
        kind: 1,
        tags: [
          ['expiration', '1700000300'],
        ],
        content: 'vencido',
        sig: hexFrom('sig-vencido') + hexFrom('sig-vencido2'),
      ),
    );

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
          '#t': ['tema"con\\escapes'],
          'limit': 2,
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 0,
        },
      ],
      [
        {'limit': 100},
      ],
    ]) {
      final filters = [for (final f in testCase) Filter(f)];
      final events = store.queryWithMore(filters);
      final bytes = store.queryBytesWithMore(filters);
      expect(bytes.hasMore, events.hasMore, reason: '$testCase');
      expect(
        [for (final e in bytes.events) e.id],
        [for (final e in events.events) e.id],
        reason: '$testCase',
      );
      expect(
        [for (final e in bytes.events) jsonDecode(utf8.decode(e.bytes))],
        [for (final e in events.events) e.toJson()],
        reason: '$testCase',
      );
      // Without AUTH the wrap does not appear even in the broad one without kinds.
      expect(
        bytes.events.map((e) => e.id),
        isNot(contains(wrapId)),
        reason: '$testCase',
      );
      expect(
        bytes.events.map((e) => e.id),
        isNot(contains(expiredId)),
        reason: '$testCase',
      );
    }

    // With recipient AUTH, the wrap is served.
    final withAuth = store.queryBytesWithMore(
      [
        Filter({
          'kinds': [1059],
          'limit': 10,
        }),
      ],
      authenticated: {recipient},
    );
    expect([for (final e in withAuth.events) e.id], [wrapId]);
    final withoutAuth = store.queryBytesWithMore([
      Filter({
        'kinds': [1059],
        'limit': 10,
      }),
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

  // The by-ids batch fetch selects only the payload and
  // reads the map key back out of the assembled JSON, and
  // caches the statement text per batch length: keys must
  // stay exact across batch sizes and shapes, including a
  // stored id of another length (written directly,
  // bypassing validation), and expired/missing ids stay
  // absent.
  test('bytesByIds/textsByIds keys exact across batch sizes', () async {
    final dir = await Directory.systemTemp.createTemp('req_bytes_ids');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    final author = hexFrom('autor-bytes-ids');
    final ids = <String>[];
    for (var i = 0; i < 40; i++) {
      final id = hexFrom('bytes-ids-$i');
      ids.add(id);
      store.save(
        Event(
          id: id,
          pubkey: author,
          createdAt: 1700000000 + i,
          kind: 1,
          tags: const [],
          content: 'nota $i',
          sig: hexFrom('sig-ids-$i') + hexFrom('sig2-ids-$i'),
        ),
      );
    }
    const oddId = 'id-corto-directo';
    store.db.execute(
      'INSERT INTO events (id, pubkey, created_at, kind, tags, '
      'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, NULL)',
      [oddId, author, 1700001000, '[]', 'directa', hexFrom('sig-odd')],
    );
    final expiredId = hexFrom('bytes-ids-vencida');
    store.db.execute(
      'INSERT INTO events (id, pubkey, created_at, kind, tags, '
      'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
      [
        expiredId,
        author,
        1700001001,
        '[]',
        'vencida',
        hexFrom('sig-exp'),
        DateTime.now().millisecondsSinceEpoch ~/ 1000 - 10,
      ],
    );

    for (final batch in [
      [ids[0]],
      ids.sublist(0, 7),
      [...ids, oddId, expiredId, hexFrom('nunca-ids')],
      [oddId],
      ids.sublist(0, 7),
      // Duplicated ids in one batch: the VALUES join
      // probes each copy, the map/set must still carry
      // each live id once and the expired one never.
      [ids[0], ids[0], ids[1], oddId, oddId, expiredId, expiredId],
    ]) {
      final expected = {
        for (final id in batch)
          if (id != expiredId && ids.contains(id) || id == oddId) id,
      };
      final bytes = store.bytesByIds(batch);
      expect(bytes.keys.toSet(), expected, reason: 'batch ${batch.length}');
      for (final entry in bytes.entries) {
        expect(jsonDecode(utf8.decode(entry.value))['id'], entry.key);
      }
      final texts = store.textsByIds(batch);
      expect(texts.keys.toSet(), expected, reason: 'batch ${batch.length}');
      for (final entry in texts.entries) {
        expect(jsonDecode(entry.value)['id'], entry.key);
        expect(utf8.encode(entry.value), bytes[entry.key]);
      }
      expect(store.liveIds(batch), expected, reason: 'batch ${batch.length}');
    }
    expect(store.bytesByIds(const []), isEmpty);
    expect(store.textsByIds(const []), isEmpty);
    store.close();
  });
}
