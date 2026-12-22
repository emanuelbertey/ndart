/// WebSocket multi-isolate (ws_workers.dart): sharding,
/// exact per-IP limits across isolates, broadcast crossing
/// isolates, duplicate across isolates, private only to
/// its owner, ban/blockip propagated, signature verified
/// in the worker, reader pool off by default with multi
/// WS and fallback to one isolate. Config: WS 8, SQL 0, cuckoo 8.
library;

import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/ws_shard.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

Future<(RelayConfig, List<String>)> loadToml(String text) async {
  final dir = await Directory.systemTemp.createTemp('ws_cfg');
  final f = File('${dir.path}/relay.toml');
  await f.writeAsString(text);
  final r = RelayConfig.load(path: f.path, environment: const {});
  await dir.delete(recursive: true);
  return r;
}

void main() {
  group('config isolates WS 8 / SQL 0 / cuckoo 8', () {
    test('defaults: ws 8, sql readers 0 (off), cuckoo 8 MB', () {
      const c = RelayConfig();
      expect(c.wsWorkers, 8);
      expect(c.sqlReaderWorkers, 0);
      expect(c.cuckooCacheMb, 8);
      expect(c.sqlReaderWorkersExplicit, isFalse);
    });

    test('TOML explicit values; sql explicit flag set', () async {
      final (c, warnings) = await loadToml(
        '[server]\n'
        'ws_workers = 4\n'
        'sql_reader_workers = 2\n'
        '[cache]\n'
        'cuckoo_mb = 16\n',
      );
      expect(c.wsWorkers, 4);
      expect(c.sqlReaderWorkers, 2);
      expect(c.sqlReaderWorkersExplicit, isTrue);
      expect(c.cuckooCacheMb, 16);
      expect(warnings.where((a) => a.contains('ws_workers')), isEmpty);
    });

    test('invalid value warns and keeps default 8', () async {
      final (c, warnings) = await loadToml('[server]\nws_workers = "x"\n');
      expect(c.wsWorkers, 8);
      expect(warnings.any((a) => a.contains('ws_workers')), isTrue);
    });

    test('no Spanish aliases for the new keys', () async {
      final (c, warnings) = await loadToml(
        '[server]\n'
        'trabajadores_ws = 2\n'
        'lectores_sql = 2\n',
      );
      expect(c.wsWorkers, 8);
      expect(c.sqlReaderWorkers, 0);
      expect(c.sqlReaderWorkersExplicit, isFalse);
      expect(warnings.length, greaterThanOrEqualTo(2));
    });

    test('ipShard is stable and spreads', () {
      expect(ipShard('203.0.113.7', 4), ipShard('203.0.113.7', 4));
      final seen = {for (var i = 0; i < 200; i++) ipShard('203.0.113.$i', 4)};
      expect(seen.length, 4);
    });
  });

  group('multi-isolate relay', () {
    late RelayTest r;
    setUp(() async {
      r = await start(config: const RelayConfig(wsWorkers: 4));
    });
    tearDown(() => r.close());

    test('listeners > 1, reader pool off, verify pool capped', () {
      expect(r.relay.wsListeners, greaterThan(1));
      // WS isolates read SQL themselves: no reader pool.
      expect(r.relay.sqlReaderWorkers, 0);
      // Workers verify their own EVENTs: main pool is 1.
      expect(r.relay.verificationWorkers, 1);
    });

    test('connections spread and broadcast crosses isolates', () async {
      final clients = <WsClient>[];
      for (var i = 0; i < 24; i++) {
        clients.add(await r.connect());
      }
      final counts = await r.relay.wsConnectionCounts();
      expect(
        counts.where((c) => c > 0).length,
        greaterThanOrEqualTo(2),
        reason: 'counts=$counts',
      );
      for (final c in clients) {
        c.send([
          'REQ',
          's',
          {
            'kinds': [1],
          },
        ]);
      }
      for (final c in clients) {
        var m = await c.next();
        while (m[0] != 'EOSE') {
          m = await c.next();
        }
      }
      final keys = NostrKeys.generate();
      final event = Event.create(keys, kind: 1, content: 'hello multi');
      final editor = await r.connect();
      final ok = await publish(editor, event);
      expect(ok[2], isTrue, reason: '$ok');
      await editor.ws.close();
      for (final c in clients) {
        final m = await c.next();
        expect(m[0], 'EVENT');
        expect((m[2] as Map)['id'], event.id);
      }
      for (final c in clients) {
        await c.ws.close();
      }
    });

    test(
      'duplicate across connections stored once; bad sig rejected',
      () async {
        final a = await r.connect();
        final b = await r.connect();
        final keys = NostrKeys.generate();
        final event = Event.create(keys, kind: 1, content: 'dup');
        expect((await publish(a, event))[2], isTrue);
        final ok2 = await publish(b, event);
        expect(ok2[2], isTrue);
        expect('${ok2[3]}', contains('duplicate'));
        final result = await reqUntilEose(b, 'q', {
          'ids': [event.id],
        });
        expect(result.events.length, 1);
        // Invalid signature: the worker rejects it without storing.
        final bad = event.toJson();
        bad['content'] = 'other';
        b.send(['EVENT', bad]);
        final badOk = await b.next();
        expect(badOk[0], 'OK');
        expect(badOk[2], isFalse);
        await a.ws.close();
        await b.ws.close();
      },
    );

    test('private 30078 only to its authenticated owner', () async {
      final owner = await r.connect();
      final other = await r.connect();
      final keys = NostrKeys.generate();
      await authenticate(owner, keys);
      final event = Event.create(
        keys,
        kind: 30078,
        content: 'secret',
        tags: [
          ['d', 'app'],
        ],
      );
      expect((await publish(owner, event))[2], isTrue);
      final foreign = await reqUntilEose(other, 'q1', {
        'kinds': [30078],
      });
      expect(foreign.events, isEmpty);
      final own = await reqUntilEose(owner, 'q2', {
        'kinds': [30078],
      });
      expect(own.events.length, 1);
      await owner.ws.close();
      await other.ws.close();
    });

    test('banpubkey rejects then unban accepts; NIP-11 works', () async {
      final c = await r.connect();
      final keys = NostrKeys.generate();
      final e1 = Event.create(keys, kind: 1, content: 'before');
      expect((await publish(c, e1))[2], isTrue);
      r.relay.session.management.addToList('banpubkey', keys.publicKey);
      final e2 = Event.create(keys, kind: 1, content: 'banned');
      expect((await publish(c, e2))[2], isFalse);
      r.relay.session.management.removeFromList('banpubkey', keys.publicKey);
      final e3 = Event.create(keys, kind: 1, content: 'unbanned');
      expect((await publish(c, e3))[2], isTrue);
      final info = await r.info11();
      expect(info['name'], isNotNull);
      await c.ws.close();
    });

    test('blockip propagates to workers and lifts', () async {
      r.relay.session.management.addToList('blockip', '127.0.0.1');
      var rejected = false;
      for (var i = 0; i < 20 && !rejected; i++) {
        try {
          final c = await r.connect();
          await c.ws.close();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        } catch (_) {
          rejected = true;
        }
      }
      expect(rejected, isTrue);
      r.relay.session.management.removeFromList('blockip', '127.0.0.1');
      WsClient? c;
      for (var i = 0; i < 20 && c == null; i++) {
        try {
          c = await r.connect();
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      expect(c, isNotNull);
      await c!.ws.close();
    });
  });

  test('per-IP cap exact across isolates', () async {
    final r = await start(
      config: const RelayConfig(wsWorkers: 4, maxConnectionsPerIp: 2),
    );
    addTearDown(r.close);
    final open = <WsClient>[];
    var rejectedCount = 0;
    for (var i = 0; i < 6; i++) {
      try {
        open.add(await r.connect());
      } catch (_) {
        rejectedCount++;
      }
    }
    expect(open.length, 2);
    expect(rejectedCount, 4);
    for (final c in open) {
      await c.ws.close();
    }
  });

  test('explicit sql_reader_workers reactivates reader pool', () async {
    final r = await start(
      config: const RelayConfig(
        wsWorkers: 4,
        sqlReaderWorkers: 2,
        sqlReaderWorkersExplicit: true,
      ),
    );
    addTearDown(r.close);
    expect(r.relay.wsListeners, greaterThan(1));
    expect(r.relay.sqlReaderWorkers, greaterThan(0));
  });

  test('single isolate: reader pool off by default, explicit on', () async {
    final r = await start(config: const RelayConfig(wsWorkers: 1));
    addTearDown(r.close);
    expect(r.relay.wsListeners, 1);
    expect(r.relay.sqlReaderWorkers, 0);
    final r2 = await start(
      config: const RelayConfig(
        wsWorkers: 1,
        sqlReaderWorkers: 2,
        sqlReaderWorkersExplicit: true,
      ),
    );
    addTearDown(r2.close);
    expect(r2.relay.sqlReaderWorkers, greaterThan(0));
  });

  test('ws_workers = 0 in TOML: main isolate only, classic behavior', () async {
    final (c, _) = await loadToml('[server]\nws_workers = 0\n');
    expect(c.wsWorkers, 0);
    final r = await start(config: c);
    addTearDown(r.close);
    expect(r.relay.wsListeners, 1);
    final a = await r.connect();
    final b = await r.connect();
    b.send([
      'REQ',
      's',
      {
        'kinds': [1],
      },
    ]);
    expect((await b.next())[0], 'EOSE');
    final keys = NostrKeys.generate();
    final event = Event.create(keys, kind: 1, content: 'main only');
    expect((await publish(a, event))[2], isTrue);
    final live = await b.next();
    expect(live[0], 'EVENT');
    expect((live[2] as Map)['id'], event.id);
    final result = await reqUntilEose(b, 'q', {
      'kinds': [1],
    });
    expect(result.events.length, 1);
    await a.ws.close();
    await b.ws.close();
  });

  test('in-memory fallback: one isolate, publish and REQ work', () async {
    final store = SqliteStore.open(':memory:', const RelayConfig());
    final relay = RelayNostr(store, config: const RelayConfig(wsWorkers: 8));
    await relay.listen(port: 0);
    addTearDown(() async {
      await relay.stop();
      store.close();
    });
    expect(relay.wsListeners, 1);
    final c = WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final keys = NostrKeys.generate();
    final event = Event.create(keys, kind: 1, content: 'memory');
    expect((await publish(c, event))[2], isTrue);
    final result = await reqUntilEose(c, 'q', {
      'kinds': [1],
    });
    expect(result.events.length, 1);
    await c.ws.close();
  });
}
