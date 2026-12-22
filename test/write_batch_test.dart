/// Group commit (write_batch.dart): one frame of validated
/// events commits in one transaction, OK and broadcast run
/// after the commit in arrival order, duplicates and
/// replaceables inside the frame resolve as they did one
/// by one, and one event failing at the SQL level does not
/// take the rest of the frame down.
library;

import 'dart:convert';
import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/write_batch.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

Event note(NostrKeys keys, String content, int createdAt, {int kind = 1}) =>
    Event.create(keys, kind: kind, content: content, createdAt: createdAt);

void main() {
  test('batch: duplicates and replaceables resolve in order', () async {
    final dir = await Directory.systemTemp.createTemp('write_batch');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    final keys = NostrKeys.generate();
    final a = note(keys, 'a', 1700000000);
    final older = note(keys, 'old profile', 1700000000, kind: 0);
    final newer = note(keys, 'new profile', 1700000100, kind: 0);
    final result = store.saveBatch([a, a, older, newer, older]);
    expect(result.stored, [true, false, true, true, false]);
    expect(result.errors, everyElement(isNull));
    final profiles = store.query([
      Filter({
        'kinds': [0],
      }),
    ]);
    expect(profiles.single.content, 'new profile');
    store.close();
  });

  test('batch: one SQL failure drops only its event', () async {
    final dir = await Directory.systemTemp.createTemp('write_batch_err');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    final store = SqliteStore.open(path);
    // Force an insert failure for one content value.
    final raw = sqlite3.open(path);
    raw.execute(
      "CREATE TRIGGER fail_boom BEFORE INSERT ON events "
      "WHEN new.content = 'boom' "
      "BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    raw.close();
    final keys = NostrKeys.generate();
    final result = store.saveBatch([
      note(keys, 'before', 1700000000),
      note(keys, 'boom', 1700000001),
      note(keys, 'after', 1700000002),
    ]);
    expect(result.stored, [true, false, true]);
    expect(result.errors[1], isNotNull);
    expect(
      store
          .query([
            Filter({
              'kinds': [1],
            }),
          ])
          .map((e) => e.content),
      containsAll(['before', 'after']),
    );
    store.close();
  });

  test('frame: OK after commit, broadcast in arrival order', () async {
    final dir = await Directory.systemTemp.createTemp('write_batch_ws');
    addTearDown(() => dir.delete(recursive: true));
    final config = RelayConfig(
      wsWorkers: 0,
      writeFrameMs: 50,
      writeBatchMax: 1000,
      messageBurst: 1000,
      messagesPerSecond: 1000,
    );
    final store = SqliteStore.open('${dir.path}/relay.db', config);
    final relay = RelayNostr(store, config: config);
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    final subscriber = WsClient(await WebSocket.connect(url));
    subscriber.send([
      'REQ',
      'sub',
      {
        'kinds': [1],
      },
    ]);
    expect((await subscriber.next())[0], 'EOSE');
    final publisher = WsClient(await WebSocket.connect(url));
    final keys = NostrKeys.generate();
    final events = [
      for (var i = 0; i < 5; i++) note(keys, 'n$i', 1700000000 + i),
    ];
    for (final e in events) {
      publisher.send(['EVENT', e.toJson()]);
    }
    // Same event again inside the same frame: duplicate.
    publisher.send(['EVENT', events.first.toJson()]);
    final oks = [for (var i = 0; i < 6; i++) await publisher.next()];
    expect(oks.map((ok) => ok[2]), everyElement(isTrue));
    expect(oks.last[3], contains('duplicate'));
    // Broadcasts arrive in arrival order, once each.
    final seen = [for (var i = 0; i < 5; i++) await subscriber.next()];
    expect(seen.map((m) => (m[2] as Map)['content']), [
      'n0',
      'n1',
      'n2',
      'n3',
      'n4',
    ]);
    // And they are queryable: the commit already happened.
    final reader = WsClient(await WebSocket.connect(url));
    reader.send([
      'REQ',
      'q',
      {
        'kinds': [1],
        'limit': 5,
      },
    ]);
    var count = 0;
    while (true) {
      final m = await reader.next();
      if (m[0] == 'EOSE') break;
      count++;
    }
    expect(count, 5);
    await subscriber.ws.close();
    await publisher.ws.close();
    await reader.ws.close();
    await relay.stop();
    store.close();
  });

  test('size cap flushes without waiting for the frame', () async {
    final dir = await Directory.systemTemp.createTemp('write_batch_cap');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    final batch = WriteBatch(store, frameMs: 60000, maxBatch: 3);
    final keys = NostrKeys.generate();
    final done = <bool>[];
    for (var i = 0; i < 3; i++) {
      batch.add(note(keys, 'c$i', 1700000000 + i), (stored, error) {
        expect(error, isNull);
        done.add(stored);
      });
    }
    expect(done, [true, true, true]);
    expect(batch.pending, 0);
    store.close();
  });

  test('config: write frame keys from TOML, invalid keeps defaults', () async {
    final dir = await Directory.systemTemp.createTemp('write_batch_cfg');
    addTearDown(() => dir.delete(recursive: true));
    Future<RelayConfig> load(String toml) async {
      final f = File('${dir.path}/relay.toml');
      await f.writeAsString(toml);
      return RelayConfig.load(path: f.path, environment: {}).$1;
    }

    final custom = await load(
      '[database]\nwrite_frame_ms = 10\nwrite_batch_max = 500\n',
    );
    expect(custom.writeFrameMs, 10);
    expect(custom.writeBatchMax, 500);
    final defaults = await load(
      '[database]\nwrite_frame_ms = -1\nwrite_batch_max = "many"\n',
    );
    expect(defaults.writeFrameMs, 25);
    expect(defaults.writeBatchMax, 1000);
    expect(jsonEncode(custom.writeFrameMs), '10');
  });

  test('batch tags: multi-row insert, coordinate loser tags gone', () {
    final dir = Directory.systemTemp.createTempSync('write_batch_tags');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final keys = NostrKeys.generate();
    final v1 = Event.create(
      keys,
      kind: 0,
      content: '{}',
      tags: [
        ['t', 'viejo'],
        ['t', 'comun'],
      ],
      createdAt: 1700000000,
    );
    final v2 = Event.create(
      keys,
      kind: 0,
      content: '{}',
      tags: [
        ['t', 'nuevo'],
        ['t', 'comun'],
      ],
      createdAt: 1700000010,
    );
    final note = Event.create(
      keys,
      kind: 1,
      content: 'hola',
      tags: [
        ['t', 'comun'],
      ],
      createdAt: 1700000020,
    );
    final result = store.saveBatch([v1, note, v2]);
    expect(result.stored, [true, true, true]);
    int countTag(String value) => store.count([
      Filter({
        '#t': [value],
      }),
    ]);
    // v1 lost its coordinate to v2 in the same batch: its
    // exclusive tag must not survive the multi-row insert,
    // and the shared tag counts v2 + note, not v1.
    expect(countTag('viejo'), 0);
    expect(countTag('nuevo'), 1);
    expect(countTag('comun'), 2);
  });
}
