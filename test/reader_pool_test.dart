/// Reader isolate pool (reader_pool.dart): a cold REQ
/// reply computed on a reader's own read-only connection
/// must be byte-identical to the main isolate's, with the
/// same private/group gates and `more` hint; a write
/// landing while a reader query runs must never be hidden
/// by the hot cache afterwards; and every fallback (pool
/// disabled, in-memory store, encrypted database) answers
/// on the main isolate as before.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/database_encryption.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/session.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(String name,
        {String? author,
        int kind = 1,
        int createdAt = 1700000000,
        List<List<String>> tags = const [],
        String? content}) =>
    Event(
      id: hexOf(name),
      pubkey: author ?? hexOf('author-reader'),
      createdAt: createdAt,
      kind: kind,
      tags: tags,
      content: content ?? 'content $name',
      sig: hexOf('sig-$name') + hexOf('sig2-$name'),
    );

void main() {
  test('reader reply is byte-identical, gates included', () async {
    final dir = await Directory.systemTemp.createTemp('reader_pool');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final recipient = hexOf('recipient-reader');
    for (var i = 0; i < 60; i++) {
      store.save(ev('note-$i',
          createdAt: 1700000000 + i,
          tags: [
            ['t', 'tema${i % 3}']
          ],
          content: 'nota $i con "comillas" y unicode ñ'));
    }
    store.save(ev('wrap-reader', kind: 1059, createdAt: 1700001000, tags: [
      ['p', recipient]
    ]));
    store.save(ev('group-reader', kind: 9, createdAt: 1700001001, tags: [
      ['h', 'group-reader']
    ]));
    final session = Session(store, verificationWorkers: 0, readerWorkers: 2);
    addTearDown(session.readerPool.close);
    await session.readerPool.start();
    expect(session.readerPool.ready, 2);

    Future<void> sameAsMain(List<Filter> filters,
        {Set<String> authenticated = const {},
        Set<String> hideGroups = const {}}) async {
      final expected = store.queryBytesWithMore(filters,
          authenticated: authenticated, hideGroups: hideGroups);
      final got = await session.reqQueryBytes(filters,
          totalLimit: 100,
          authenticated: authenticated,
          hideGroups: hideGroups);
      expect([for (final e in got.events) e.id],
          [for (final e in expected.events) e.id]);
      expect([for (final e in got.events) utf8.decode(e.bytes)],
          [for (final e in expected.events) utf8.decode(e.bytes)]);
      expect(got.hasMore, expected.hasMore);
    }

    await sameAsMain([
      Filter({
        'kinds': [1],
        'limit': 100
      })
    ]);
    await sameAsMain([
      Filter({
        '#t': ['tema1'],
        'limit': 100
      })
    ]);
    await sameAsMain([
      Filter({
        'kinds': [1059],
        'limit': 100
      })
    ]);
    await sameAsMain([
      Filter({
        'kinds': [1059],
        'limit': 100
      })
    ], authenticated: {
      recipient
    });
    await sameAsMain([
      Filter({
        'kinds': [9],
        'limit': 100
      })
    ], hideGroups: {
      'group-reader'
    });
    await sameAsMain([
      Filter({
        'kinds': [1],
        'limit': 100,
        'search': 'unicode'
      })
    ]);
    // Concurrent replies all arrive complete and ordered.
    final replies = await Future.wait([
      for (var i = 0; i < 8; i++)
        session.reqQueryBytes([
          Filter({
            'kinds': [1],
            'limit': 100,
            'until': 1700000059 - i
          })
        ], totalLimit: 100),
    ]);
    for (var i = 0; i < 8; i++) {
      expect(replies[i].events, hasLength(60 - i));
      expect(replies[i].events.first.id, hexOf('note-${59 - i}'));
    }
  });

  test('a write during a reader query is never hidden by the cache', () async {
    final dir = await Directory.systemTemp.createTemp('reader_write');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    for (var i = 0; i < 40; i++) {
      store.save(ev('base-$i', createdAt: 1700000000 + i));
    }
    final session = Session(store, verificationWorkers: 0, readerWorkers: 2);
    addTearDown(session.readerPool.close);
    await session.readerPool.start();
    final filter = Filter({
      'kinds': [1],
      'limit': 100
    });
    for (var round = 0; round < 20; round++) {
      final pending = session.reqQueryBytes([filter], totalLimit: 100);
      // The write lands while the reader may still be
      // computing the reply above.
      store.save(ev('fresh-$round', createdAt: 1700001000 + round));
      await pending;
      final after = await session.reqQueryBytes([filter], totalLimit: 100);
      expect(after.events.first.id, hexOf('fresh-$round'),
          reason: 'round $round served a stale cached reply');
    }
  });

  test('fallbacks answer on the main isolate', () async {
    final dir = await Directory.systemTemp.createTemp('reader_fallback');
    addTearDown(() => dir.delete(recursive: true));

    // Pool disabled.
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    store.save(ev('only', createdAt: 1700000001));
    final disabled = Session(store, verificationWorkers: 0, readerWorkers: 0);
    expect(disabled.readerPool.active, isFalse);
    final filter = Filter({
      'kinds': [1],
      'limit': 100
    });
    expect(
        (await disabled.reqQueryBytes([filter], totalLimit: 100))
            .events
            .single
            .id,
        hexOf('only'));

    // In-memory store: no file for a reader to open.
    final memory = SqliteStore.open(':memory:');
    addTearDown(memory.close);
    final memorySession =
        Session(memory, verificationWorkers: 0, readerWorkers: 2);
    expect(memorySession.readerPool.active, isFalse);
    expect(
        (await memorySession.reqQueryBytes([filter], totalLimit: 100)).events,
        isEmpty);

    // Encrypted database: the passphrase never reaches a
    // reader isolate, so the pool stays off.
    final encrypted = SqliteStore.openEncrypted(
        '${dir.path}/encrypted.db', const DatabaseEncryption('clave-test'));
    addTearDown(encrypted.close);
    encrypted.save(ev('secret', createdAt: 1700000002));
    final encryptedSession =
        Session(encrypted, verificationWorkers: 0, readerWorkers: 2);
    expect(encryptedSession.readerPool.active, isFalse);
    expect(
        (await encryptedSession.reqQueryBytes([filter], totalLimit: 100))
            .events
            .single
            .id,
        hexOf('secret'));
  });

  test('lone asker stays on main, second asker dispatches', () async {
    final dir = await Directory.systemTemp.createTemp('reader_pool');
    addTearDown(() => dir.delete(recursive: true));
    // Hot cache off: every query here must be cold, or a
    // hit would never reach the dispatch decision.
    const config = RelayConfig(queriesCacheMb: 0);
    final store = SqliteStore.open('${dir.path}/relay.db', config);
    addTearDown(store.close);
    for (var i = 0; i < 60; i++) {
      store.save(ev('ask-$i', createdAt: 1700000000 + i));
    }
    final session = Session(store,
        verificationWorkers: 0, readerWorkers: 2, config: config);
    addTearDown(session.readerPool.close);
    await session.readerPool.start();
    expect(session.readerPool.ready, 2);
    final filter = Filter({
      'kinds': [1],
      'limit': 100
    });
    final a = Object();
    final b = Object();

    // One connection asking alone: no reader job is ever
    // queued, the reply is the main isolate's, identical.
    final lone =
        await session.reqQueryBytes([filter], totalLimit: 100, asker: a);
    expect(session.readerPool.inFlight, 0);
    expect(lone.events, hasLength(60));
    final loneAgain =
        await session.reqQueryBytes([filter], totalLimit: 100, asker: a);
    expect(session.readerPool.inFlight, 0);
    expect([for (final e in loneAgain.events) e.id],
        [for (final e in lone.events) e.id]);

    // A second distinct asker inside the window: the
    // query dispatches to a reader (in flight before any
    // await) and still answers identically.
    final pending = session.reqQueryBytes([filter], totalLimit: 100, asker: b);
    expect(session.readerPool.inFlight, 1);
    final shared = await pending;
    expect([for (final e in shared.events) e.id],
        [for (final e in lone.events) e.id]);
    expect([for (final e in shared.events) utf8.decode(e.bytes)],
        [for (final e in lone.events) utf8.decode(e.bytes)]);
  });

  test('REQ over WebSocket with readers active', () async {
    final r = await start();
    addTearDown(r.close);
    expect(
        r.relay.session.readerPool.ready, r.relay.session.readerPool.workers);
    for (var i = 0; i < 50; i++) {
      r.store.save(ev('ws-$i', createdAt: 1700000000 + i));
    }
    final c = await r.connect();
    final reply = await reqUntilEose(c, 'sub', {
      'kinds': [1],
      'limit': 100
    });
    expect(reply.events, hasLength(50));
    expect(reply.events.first['id'], hexOf('ws-49'));
    expect(reply.eose[0], 'EOSE');
    await c.ws.close();
  });
}
