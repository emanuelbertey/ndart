/// Repeated one-letter tags on save (sqlite_prepared.dart):
/// only one row per (name, value) is indexed — the event_tags
/// PK already discarded the rest — but the stored event
/// keeps all its tags just as they came.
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
  test('repeated tags: one row per value, event tags intact', () async {
    final dir = await Directory.systemTemp.createTemp('repeated_tags');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    final tags = [
      for (var i = 0; i < 2000; i++) ['e', 'x'],
      ['e', 'y'],
      ['p', 'x'],
      ['t', 'nostr'],
      ['t', 'nostr'],
    ];
    final event = Event(
      id: hexFrom('repetidos'),
      pubkey: hexFrom('autor'),
      createdAt: 1700000000,
      kind: 1,
      tags: tags,
      content: 'nota con tags repetidos',
      sig: hexFrom('sig') + hexFrom('sig2'),
    );
    expect(store.save(event), isTrue);

    // One row per distinct (name, value): e/x, e/y, p/x, t/nostr.
    final rows = store.db.select(
      'SELECT name, value FROM event_tags ORDER BY name, value',
    );
    expect(
      [for (final f in rows) '${f['name']}=${f['value']}'],
      ['e=x', 'e=y', 'p=x', 't=nostr'],
    );

    // The event is served only once by #e and with its 2,004 tags.
    final served = store.query([
      Filter({
        '#e': ['x'],
      }),
    ]);
    expect(served, hasLength(1));
    expect(served.single.tags, hasLength(tags.length));
  });

  test(
    'more than 24 useful: duplicates on both sides of the threshold',
    () async {
      final dir = await Directory.systemTemp.createTemp('tags_threshold');
      addTearDown(() => dir.delete(recursive: true));
      final store = SqliteStore.open('${dir.path}/relay.db');
      addTearDown(store.close);

      // 30 distinct values cross the threshold where
      // deduplication goes from scan to set; the later repeats
      // (including the `t` with another capitalization, which
      // is indexed in lowercase) add no rows, and long-name
      // or valueless tags are not indexed.
      final tags = [
        for (var i = 0; i < 30; i++) ['e', 'v$i'],
        ['e', 'v0'],
        ['e', 'v29'],
        ['t', 'Bitcoin'],
        ['t', 'BITCOIN'],
        ['p', 'v0'],
        ['alt', 'texto'],
        ['relay', 'wss://ejemplo.com'],
        ['q'],
      ];
      final event = Event(
        id: hexFrom('umbral'),
        pubkey: hexFrom('autor'),
        createdAt: 1700000000,
        kind: 1,
        tags: tags,
        content: 'nota que cruza el umbral',
        sig: hexFrom('sig') + hexFrom('sig2'),
      );
      expect(store.save(event), isTrue);

      final rows = store.db.select(
        'SELECT name, value FROM event_tags ORDER BY name, value',
      );
      expect([
        for (final f in rows) '${f['name']}=${f['value']}',
      ], [for (var i = 0; i < 30; i++) 'e=v$i', 'p=v0', 't=bitcoin']..sort());
    },
  );
}
