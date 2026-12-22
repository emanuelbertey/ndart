// Own limits: oversized message, subscriptions, filters and
// limit are rejected/bounded without bringing the relay down (banco/limites.py
// measures the same with Python users).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/limits.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('querying bounds to maxLimit even without asking limit', () async {
    final dir = await Directory.systemTemp.createTemp('relay_limits');
    final store = SqliteStore.open('${dir.path}/relay.db');
    for (var i = 0; i < maxLimit + 5; i++) {
      store.save(
        Event(
          id: i.toRadixString(16).padLeft(64, '0'),
          pubkey: 'a' * 64,
          createdAt: 1700000000 + i,
          kind: 1,
          tags: const [],
          content: 'evento $i',
          sig: 'b' * 128,
        ),
      );
    }
    expect(
      store.query([
        Filter({
          'kinds': [1],
        }),
      ]).length,
      maxLimit,
    );
    expect(
      store.query([
        Filter({
          'kinds': [1],
          'limit': 99999,
        }),
      ]).length,
      maxLimit,
    );
    store.close();
    await dir.delete(recursive: true);
  });

  test('WS abuse rejected and relay healthy', () async {
    final dir = await Directory.systemTemp.createTemp('relay_limits_ws');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final keys = NostrKeys.generate();

    // Oversized message: NOTICE without parsing or storing.
    final large = Event.create(keys, kind: 1, content: 'x' * 200000);
    client.send(['EVENT', large.toJson()]);
    final rLarge = await client.next();
    expect(rLarge[0], 'NOTICE');
    expect(store.totalCount, 0);

    // Too many tags: OK false before verifying signature.
    final manyTags = Event.create(
      keys,
      kind: 1,
      content: 'tags',
      tags: [
        for (var i = 0; i <= maxTags; i++) ['t', 'v$i'],
      ],
    );
    client.send(['EVENT', manyTags.toJson()]);
    final rTags = await client.next();
    expect(rTags[0], 'OK');
    expect(rTags[2], isFalse);
    expect(rTags[3], contains('tags'));

    // Mistyped filter and REQ with too many filters: CLOSED.
    client.send([
      'REQ',
      'malo',
      {
        'kinds': ['x'],
      },
    ]);
    expect((await client.next())[0], 'CLOSED');
    client.send([
      'REQ',
      'muchos',
      for (var i = 0; i <= maxFilters; i++)
        {
          'kinds': [1],
        },
    ]);
    expect((await client.next())[0], 'CLOSED');
    client.send([
      'REQ',
      'valores',
      {
        'authors': [for (var i = 0; i <= maxFilterValues; i++) '$i'],
      },
    ]);
    expect((await client.next())[0], 'CLOSED');

    // Subscriptions: maxSubscriptions get in, the next CLOSED;
    // reusing an existing id is still allowed.
    for (var i = 0; i < maxSubscriptions; i++) {
      client.send([
        'REQ',
        'sub$i',
        {
          'kinds': [1],
          'limit': 1,
        },
      ]);
      expect(await client.next(), ['EOSE', 'sub$i']);
    }
    client.send([
      'REQ',
      'una-mas',
      {
        'kinds': [1],
      },
    ]);
    expect((await client.next())[0], 'CLOSED');
    client.send([
      'REQ',
      'sub0',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    expect(await client.next(), ['EOSE', 'sub0']);

    // Normal user keeps publishing.
    final normal = Event.create(keys, kind: 1, content: 'hola');
    client.send(['EVENT', normal.toJson()]);
    final ok = await client.next();
    // First comes the EVENT broadcast to sub0 or the OK, by order.
    final messages = [ok, await client.next()];
    expect(
      messages.any((m) => m[0] == 'OK' && m[1] == normal.id && m[2] == true),
      isTrue,
    );

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('token bucket: burst, cut and refill', () {
    var now = 1000000;
    final bucket = TokenBucket(nowMs: () => now);
    for (var i = 0; i < messageBurst; i++) {
      expect(bucket.allow(), isTrue, reason: 'burst $i');
    }
    expect(bucket.allow(), isFalse);
    // 1 s later it refilled messagesPerSecond tokens, not one more.
    now += 1000;
    for (var i = 0; i < messagesPerSecond; i++) {
      expect(bucket.allow(), isTrue, reason: 'refill $i');
    }
    expect(bucket.allow(), isFalse);
    // Waiting long does not accumulate more than the burst.
    now += 3600000;
    for (var i = 0; i < messageBurst; i++) {
      expect(bucket.allow(), isTrue);
    }
    expect(bucket.allow(), isFalse);
  });

  test('rate-limited notice: at most one per second', () {
    var now = 1000000;
    final notice = LimitedNotice(nowMs: () => now);
    expect(notice.shouldWarn(), isTrue);
    // Flooding generates no more notices within the same second.
    for (var i = 0; i < 10000; i++) {
      expect(notice.shouldWarn(), isFalse);
    }
    now += rateLimitNoticeEveryMs - 1;
    expect(notice.shouldWarn(), isFalse);
    now += 1;
    expect(notice.shouldWarn(), isTrue);
    expect(notice.shouldWarn(), isFalse);
  });

  test('WS flood: rate-limited and another connection healthy', () async {
    final dir = await Directory.systemTemp.createTemp('relay_rate');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final keys = NostrKeys.generate();
    final ev = Event.create(keys, kind: 1, content: 'inundación');

    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final abusive = WsClient(ws);
    const total = messageBurst + 40;
    for (var i = 0; i < total; i++) {
      abusive.send(['EVENT', ev.toJson()]);
    }
    var ok = 0, rateLimited = 0;
    // Read until 2 s of silence: rejected ones no longer receive
    // a NOTICE each (cap 1 notice/s), so `total` responses
    // do not arrive.
    try {
      while (true) {
        final m = await abusive.next().timeout(const Duration(seconds: 2));
        if (m[0] == 'OK') ok++;
        if (m[0] == 'NOTICE' && '${m[1]}'.startsWith('rate-limited')) {
          rateLimited++;
        }
      }
    } on TimeoutException {
      // Silence: the relay stopped answering the flood.
    }
    // Only the burst (+ refill during drain) is processed;
    // the rest is rejected without verifying signature and almost without warning:
    // 1 notice/s, not one per rejection.
    expect(ok, lessThan(total));
    expect(rateLimited, inInclusiveRange(1, 3));
    expect(ok + rateLimited, lessThan(total));

    // Another connection does not share bucket: publishes normally.
    final ws2 = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final normal = WsClient(ws2);
    final ev2 = Event.create(keys, kind: 1, content: 'normal');
    normal.send(['EVENT', ev2.toJson()]);
    final r = await normal.next();
    expect(r[0], 'OK');
    expect(r[2], isTrue);

    await ws.close();
    await ws2.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test(
    'NIP-86 RPC: oversized body 413 without auth, small still 401',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_rpc_cap');
      final store = SqliteStore.open('${dir.path}/relay.db');
      final relay = RelayNostr(store);
      await relay.listen(port: 0);
      final http = HttpClient();
      Future<int> postRpc(List<int> body) async {
        final req = await http.postUrl(
          Uri.parse('http://127.0.0.1:${relay.port}/'),
        );
        req.headers.contentType = ContentType('application', 'nostr+json+rpc');
        req.add(body);
        final resp = await req.close();
        await resp.drain<void>();
        return resp.statusCode;
      }

      // Without a cap, this accumulated whole in memory and gave 401
      // only at the end (32 MiB -> +499 MB RSS, banco/limites.py).
      expect(await postRpc(List.filled(maxMessage + 1, 0x78)), 413);
      // A normal-sized request reaches authentication: 401.
      expect(
        await postRpc('{"method":"supportedmethods","params":[]}'.codeUnits),
        401,
      );
      http.close(force: true);
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    },
  );

  test('WS handshake does not negotiate permessage-deflate', () async {
    final dir = await Directory.systemTemp.createTemp('relay_deflate');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    // Raw handshake offering the extension: dart:io accepts it
    // by default and does not bound decompressed size, so 65 KB on
    // the wire inflated 64 MB before the maxMessage cap
    // (banco/deflate.py). Without negotiating, the compressed frame has
    // no way in and a normal client keeps working.
    final socket = await Socket.connect('127.0.0.1', relay.port);
    socket.write(
      'GET / HTTP/1.1\r\nHost: 127.0.0.1:${relay.port}\r\n'
      'Upgrade: websocket\r\nConnection: Upgrade\r\n'
      'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
      'Sec-WebSocket-Version: 13\r\n'
      'Sec-WebSocket-Extensions: permessage-deflate; '
      'client_max_window_bits\r\n\r\n',
    );
    var response = '';
    await for (final data in socket.timeout(const Duration(seconds: 10))) {
      response += String.fromCharCodes(data);
      if (response.contains('\r\n\r\n')) break;
    }
    expect(response, contains('101'));
    expect(response.toLowerCase(), isNot(contains('permessage-deflate')));
    socket.destroy();
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('per-IP connection cap: 429 and freed on close', () async {
    final dir = await Directory.systemTemp.createTemp('relay_conexiones');
    final store = SqliteStore.open('${dir.path}/relay.db');
    // Small caps to avoid opening 100 connections in the test.
    final relay = RelayNostr(store, connectionsPerIpCap: 3);
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    final open = [for (var i = 0; i < 3; i++) await WebSocket.connect(url)];
    // The fourth from the same IP does not pass the upgrade (without a cap
    // rate limit and subscriptions multiplied per connection:
    // 250 accepted from one IP, banco/limites.py).
    await expectLater(WebSocket.connect(url), throwsA(anything));
    // Closing one frees the place for another.
    await open.first.close();
    WebSocket? fresh;
    for (var i = 0; i < 50 && fresh == null; i++) {
      try {
        fresh = await WebSocket.connect(url);
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    expect(fresh, isNotNull);
    await fresh!.close();
    for (final ws in open.skip(1)) {
      await ws.close();
    }
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('mute connection without pong is cut and frees the slot', () async {
    final dir = await Directory.systemTemp.createTemp('relay_ping');
    final store = SqliteStore.open('${dir.path}/relay.db');
    // Short ping and a single slot per IP: if the mute one is not cut,
    // nobody else gets in. Without ping, the mute one held slot and
    // subscriptions forever (banco/limites.py).
    final relay = RelayNostr(
      store,
      connectionsPerIpCap: 1,
      pingInterval: const Duration(milliseconds: 100),
    );
    await relay.listen(port: 0);
    // Raw handshake: then it neither reads nor answers pong, like a
    // client that vanished without sending FIN.
    final socket = await Socket.connect('127.0.0.1', relay.port);
    socket.write(
      'GET / HTTP/1.1\r\nHost: 127.0.0.1:${relay.port}\r\n'
      'Upgrade: websocket\r\nConnection: Upgrade\r\n'
      'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
      'Sec-WebSocket-Version: 13\r\n\r\n',
    );
    final received = <int>[];
    final closed = socket.listen(received.addAll).asFuture<void>();
    // The relay sends ping (opcode 9) and with no pong closes
    // (opcode 8 / EOF) in ~2 intervals, not never.
    await closed.timeout(const Duration(seconds: 5));
    expect(
      received.any((b) => b & 0x0F == 9),
      isTrue,
      reason: 'a ping should have arrived',
    );
    // Slot freed: a normal client (answers pong by itself)
    // gets in and stays alive several ping intervals.
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    client.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    final m = await client.next();
    expect(m[0], 'EOSE');
    await ws.close();
    socket.destroy();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('slow consumer: full output queue cuts it and frees slot', () async {
    final dir = await Directory.systemTemp.createTemp('relay_slow');
    final store = SqliteStore.open('${dir.path}/relay.db');
    // Small queue and 2 slots per IP: slow + publisher fill the
    // slot; if the slow one is not cut, nobody else gets in. Without a queue
    // cap, broadcast stuff accumulated in relay memory without
    // ceiling (banco/bench_consumidor_lento.py: RSS +278 MB).
    final relay = RelayNostr(
      store,
      connectionsPerIpCap: 2,
      outputQueueCap: 512 * 1024,
    );
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    final slow = await WebSocket.connect(url);
    var eoses = 0;
    final listener = slow.listen((data) {
      if ((data as String).contains('"EOSE"')) eoses++;
    });
    for (var i = 0; i < 20; i++) {
      slow.add('["REQ","s$i",{"kinds":[20001]}]');
    }
    for (var i = 0; i < 100 && eoses < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(eoses, 20);
    listener.pause(); // stops reading: slow consumer
    final publisher = WsClient(await WebSocket.connect(url));
    final keys = NostrKeys.generate();
    for (var i = 0; i < 5; i++) {
      final ev = Event.create(keys, kind: 20001, content: 'x' * 90000);
      publisher.send(['EVENT', ev.toJson()]);
      final ok = await publisher.next();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue);
    }
    // The slow one was forgotten: a third gets in and answers healthy.
    WebSocket? fresh;
    for (var i = 0; i < 100 && fresh == null; i++) {
      try {
        fresh = await WebSocket.connect(url);
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    expect(fresh, isNotNull, reason: 'the slow one slot should have freed');
    final honest = WsClient(fresh!);
    honest.send([
      'REQ',
      'h',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    expect((await honest.next())[0], 'EOSE');
    await listener.cancel();
    await slow.close().timeout(
      const Duration(seconds: 2),
      onTimeout: () => slow,
    );
    await publisher.ws.close();
    await fresh.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test(
    'large REQ from a reading client drains in batches without being cut',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_req_large');
      final store = SqliteStore.open('${dir.path}/relay.db');
      // 60 events of 90 KB = 5.4 MB of response, 10x the queue
      // cap: queueing it all at once would cut an honest client;
      // in batches with draining it arrives complete with its EOSE.
      for (var i = 0; i < 60; i++) {
        store.save(
          Event(
            id: i.toRadixString(16).padLeft(64, '0'),
            pubkey: 'a' * 64,
            createdAt: 1700000000 + i,
            kind: 1,
            tags: const [],
            content: '$i' + 'x' * 90000,
            sig: 'b' * 128,
          ),
        );
      }
      final relay = RelayNostr(store, outputQueueCap: 512 * 1024);
      await relay.listen(port: 0);
      final client = WsClient(
        await WebSocket.connect('ws://127.0.0.1:${relay.port}'),
      );
      client.send([
        'REQ',
        'grande',
        {
          'kinds': [1],
          'limit': 60,
        },
      ]);
      var events = 0;
      while (true) {
        final m = await client.next();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT');
        events++;
      }
      expect(events, 60);
      await client.ws.close();
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    },
  );

  test(
    'REQ in one query with trimmed queue arrives complete and in order',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_req_trim');
      final store = SqliteStore.open('${dir.path}/relay.db');
      // 10 events of 90 KB with a 512 KiB queue: the worst case
      // (limit x maxMessage = 1.25 MiB) fits in 4x the queue,
      // so ids+bytes come in a single query, but
      // what is retained is trimmed to the queue (5 events) and the
      // remaining queue is fetched in batches: the reading client
      // receives all 10 in order, without being cut, and the reservation
      // is freed for the next REQ on the same connection.
      for (var i = 0; i < 10; i++) {
        store.save(
          Event(
            id: i.toRadixString(16).padLeft(64, '0'),
            pubkey: 'a' * 64,
            createdAt: 1700000000 + i,
            kind: 1,
            tags: const [],
            content: '$i' + 'x' * 90000,
            sig: 'b' * 128,
          ),
        );
      }
      final relay = RelayNostr(store, outputQueueCap: 512 * 1024);
      await relay.listen(port: 0);
      final client = WsClient(
        await WebSocket.connect('ws://127.0.0.1:${relay.port}'),
      );
      for (var lap = 0; lap < 2; lap++) {
        client.send([
          'REQ',
          'recorte$lap',
          {
            'kinds': [1],
            'limit': 10,
          },
        ]);
        final ids = <String>[];
        while (true) {
          final m = await client.next();
          if (m[0] == 'EOSE') break;
          expect(m[0], 'EVENT');
          ids.add((m[2] as Map)['id'] as String);
        }
        expect(ids, [
          for (var i = 9; i >= 0; i--) i.toRadixString(16).padLeft(64, '0'),
        ]);
      }
      await client.ws.close();
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    },
  );

  test('repeated untrimmed REQ and overlapping filters arrive whole', () async {
    final dir = await Directory.systemTemp.createTemp('relay_req_whole');
    final store = SqliteStore.open('${dir.path}/relay.db');
    for (var i = 0; i < 10; i++) {
      store.save(
        Event(
          id: i.toRadixString(16).padLeft(64, '0'),
          pubkey: 'a' * 64,
          createdAt: 1700000000 + i,
          kind: 1,
          tags: const [],
          content: 'evento $i',
          sig: 'b' * 128,
        ),
      );
    }
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final client = WsClient(
      await WebSocket.connect('ws://127.0.0.1:${relay.port}'),
    );
    final want = [
      for (var i = 9; i >= 0; i--) i.toRadixString(16).padLeft(64, '0'),
    ];
    // Same REQ three times: cold, admitted, then a hot-cache
    // hit served from the shared reply list without trimming;
    // then two overlapping filters, whose hasMore is unknown
    // and falls back to the exact count against the reply
    // size. Every lap arrives complete, in order, no `more`.
    for (var lap = 0; lap < 4; lap++) {
      client.send([
        'REQ',
        'entero$lap',
        {
          'kinds': [1],
          'limit': 10,
        },
        if (lap == 3)
          {
            'authors': ['a' * 64],
            'limit': 10,
          },
      ]);
      final ids = <String>[];
      while (true) {
        final m = await client.next();
        if (m[0] == 'EOSE') {
          expect(m.length, 2, reason: 'lap $lap EOSE without hints');
          break;
        }
        expect(m[0], 'EVENT');
        ids.add((m[2] as Map)['id'] as String);
      }
      expect(ids, want, reason: 'lap $lap');
    }
    await client.ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('negentropy records bounded with limit (cap+1)', () async {
    final dir = await Directory.systemTemp.createTemp('relay_limits_neg');
    final store = SqliteStore.open('${dir.path}/relay.db');
    for (var i = 0; i < 10; i++) {
      store.save(
        Event(
          id: i.toRadixString(16).padLeft(64, '0'),
          pubkey: 'a' * 64,
          createdAt: 1700000000 + i,
          kind: 1,
          tags: const [],
          content: 'evento $i',
          sig: 'b' * 128,
        ),
      );
    }
    final filter = Filter({
      'kinds': [1],
    });
    // With limit 4, 4 come (the handler asks cap+1 and rejects if
    // the extra row is left over, without loading the whole set).
    expect(store.records(filter, limit: 4).length, 4);
    expect(store.records(filter, limit: 11).length, 10);
    store.close();
    await dir.delete(recursive: true);
  });

  test('HTTP slowloris is cut by idle and the live WS is untouched', () async {
    final dir = await Directory.systemTemp.createTemp('relay_slowloris');
    final store = SqliteStore.open('${dir.path}/relay.db');
    // Short idle: the half-open connection falls in 1-2 ticks
    // (with the dart:io default it lived up to 240 s and did not count
    // toward the connection cap, which is WS only;
    // banco/bench_slowloris_http.py).
    final relay = RelayNostr(
      store,
      idleHttp: const Duration(milliseconds: 200),
    );
    await relay.listen(port: 0);
    // Honest WS opened before: HTTP idle must not cut it
    // (detached socket after upgrade; its life is the ping).
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final socket = await Socket.connect('127.0.0.1', relay.port);
    socket.write('GET / HTTP/1.1\r\nHost: x\r\n'); // no final CRLF
    await socket
        .listen((_) {})
        .asFuture<void>()
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('the slowloris was not cut'),
        );
    // Several idle ticks later, the WS keeps serving.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    client.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    final m = await client.next();
    expect(m[0], 'EOSE');
    await ws.close();
    socket.destroy();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('HTTP rate limit per IP: 429 past the burst, WS untouched', () async {
    final dir = await Directory.systemTemp.createTemp('relay_http_rate');
    final store = SqliteStore.open('${dir.path}/relay.db');
    // Small burst and slow refill: the test does not wait real time.
    final relay = RelayNostr(store, httpBurst: 3, httpPerSecond: 1);
    await relay.listen(port: 0);
    final http = HttpClient();
    Future<int> getInfo() async {
      final req = await http.getUrl(
        Uri.parse('http://127.0.0.1:${relay.port}/'),
      );
      final resp = await req.close();
      await resp.drain<void>();
      return resp.statusCode;
    }

    // The burst gets in (NIP-11 info), the excess is 429: without a
    // cap, flooding GET competed for the main thread
    // (banco/bench_nip11_http.py).
    expect([
      await getInfo(),
      await getInfo(),
      await getInfo(),
    ], everyElement(200));
    expect(await getInfo(), 429);
    expect(await getInfo(), 429);
    http.close(force: true);
    // The WS upgrade does not consume the HTTP bucket: with the bucket
    // empty it still connects and serves (reconnecting in burst is
    // legitimate; its cap is the per-IP connection one).
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    client.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    expect((await client.next())[0], 'EOSE');
    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('rejections without giant echo: id/subId/type/key bounded', () async {
    final dir = await Directory.systemTemp.createTemp('relay_eco');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final large = 'x' * 100000;

    // Each rejection returned ~100 KB of echo (banco/bench_eco.py);
    // now no response element passes maxEchoControl and
    // the echoed id/subId stays within maxEchoId.
    Future<List<dynamic>> rejection(List<dynamic> message) async {
      client.send(message);
      final r = await client.next();
      for (final e in r) {
        if (e is String) expect(e.length, lessThanOrEqualTo(maxEchoControl));
      }
      return r;
    }

    expect((await rejection([large]))[0], 'NOTICE');
    final rReq = await rejection([
      'REQ',
      large,
      {
        'kinds': [1],
      },
    ]);
    expect(rReq[0], 'CLOSED');
    expect((rReq[1] as String).length, maxEchoId);
    final rCount = await rejection([
      'COUNT',
      large,
      {
        'kinds': [1],
      },
    ]);
    expect((rCount[1] as String).length, maxEchoId);
    final rNeg = await rejection([
      'NEG-OPEN',
      large,
      {
        'kinds': [1],
      },
      '',
    ]);
    expect(rNeg[0], 'NEG-ERR');
    expect((rNeg[1] as String).length, maxEchoId);
    expect(
      (await rejection([
        'REQ',
        'ok',
        {
          '#$large': ['a'],
        },
      ]))[0],
      'CLOSED',
    );
    final rEvent = await rejection([
      'EVENT',
      {'id': large},
    ]);
    expect(rEvent[0], 'OK');
    expect((rEvent[1] as String).length, maxEchoId);
    // With event shape but giant id: the OK does not echo it
    // whole either (Session.send safety net).
    final rShape = await rejection([
      'EVENT',
      {
        'id': large,
        'pubkey': 'a' * 64,
        'created_at': 1,
        'kind': 1,
        'tags': [],
        'content': '',
        'sig': 'b' * 128,
      },
    ]);
    expect(rShape[0], 'OK');
    expect(rShape[2], isFalse);

    // The honest one is still served after the rejections.
    client.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    expect((await client.next())[0], 'EOSE');
    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test(
    'far-future created_at is rejected; small lead and past get in',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_futuro');
      final store = SqliteStore.open('${dir.path}/relay.db');
      final relay = RelayNostr(store);
      await relay.listen(port: 0);
      final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
      final client = WsClient(ws);
      final keys = NostrKeys.generate();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

      // Year 9999: OK false and not stored (would pin the feed and
      // poison the author's replaceable).
      final future = Event.create(
        keys,
        kind: 1,
        content: 'spam futuro',
        createdAt: 253402300799,
      );
      client.send(['EVENT', future.toJson()]);
      final rFuture = await client.next();
      expect(rFuture[0], 'OK');
      expect(rFuture[2], isFalse);
      expect(rFuture[3], contains('futuro'));
      expect(store.totalCount, 0);

      // Clock off by a few minutes: within the lead, gets in.
      final ahead = Event.create(
        keys,
        kind: 1,
        content: 'reloj corrido',
        createdAt: now + 300,
      );
      client.send(['EVENT', ahead.toJson()]);
      expect((await client.next())[2], isTrue);

      // Past without lower cap: old history gets in.
      final old = Event.create(
        keys,
        kind: 1,
        content: 'historia',
        createdAt: 1700000000,
      );
      client.send(['EVENT', old.toJson()]);
      expect((await client.next())[2], isTrue);
      expect(store.totalCount, 2);

      // NIP-11 declares the cap.
      final http = HttpClient();
      final req = await http.getUrl(
        Uri.parse('http://127.0.0.1:${relay.port}/'),
      );
      final resp = await req.close();
      final info = await resp.transform(utf8.decoder).join();
      http.close();
      expect(
        info,
        contains(
          '"created_at_upper_limit":'
          '$maxCreatedAtLeadSeconds',
        ),
      );

      await ws.close();
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    },
  );
}
