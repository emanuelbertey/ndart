/// Raw column (JSON pre-serialized on insert): the served
/// bytes are the same the SQL printf assembled,
/// a row with raw NULL (old binary) is served the same by
/// the fallback, and on reopening a database prior to the column
/// (user_version 4) the backfill fills it without changing bytes.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexFrom(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('raw == fallback == backfill, byte by byte', () async {
    final dir = await Directory.systemTemp.createTemp('raw_column');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    var store = SqliteStore.open(path, const RelayConfig(databaseRaw: true));
    final author = hexFrom('autor-raw');
    final events = <Event>[
      for (var i = 0; i < 5; i++)
        Event(
          id: hexFrom('raw-$i'),
          pubkey: author,
          createdAt: 1700000000 + i,
          kind: 1,
          tags: [
            ['t', 'tema"con\\escapes\u0001'],
            ['p', author],
          ],
          content: 'contenido $i ñandú 🦙 "comillas" \\ \n \u0001',
          sig: hexFrom('sig-raw-$i') + hexFrom('sig2-raw-$i'),
        ),
      // The assembly is one printf (event_row.dart): a %
      // in tags/content is an argument, never the format,
      // and %d carries a large created_at whole.
      Event(
        id: hexFrom('raw-percent'),
        pubkey: author,
        createdAt: 253402300799,
        kind: 1,
        tags: [
          ['t', '100%s%d%%'],
        ],
        content: '%s %d %% %x',
        sig: hexFrom('sig-raw-percent') + hexFrom('sig2-raw-percent'),
      ),
      Event(
        id: hexFrom('raw-empty'),
        pubkey: author,
        createdAt: 1700000100,
        kind: 1,
        tags: const [],
        content: '',
        sig: hexFrom('sig-raw-empty') + hexFrom('sig2-raw-empty'),
      ),
    ];
    for (final e in events) {
      expect(store.save(e), isTrue);
    }
    final filter = [
      Filter({
        'kinds': [1],
        'limit': 100,
      }),
    ];
    List<List<int>> bytes() => [
      for (final e in store.queryBytesWithMore(filter).events) e.bytes,
    ];
    final withRaw = bytes();
    expect(withRaw.length, events.length);
    // Parsed == the stored event.
    for (final b in withRaw) {
      final parsed = jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
      final original = events.singleWhere((e) => e.id == parsed['id']);
      expect(parsed, original.toJson());
    }
    // texts and batches give the same as the single query.
    expect(store.queryTextsWithMore(filter).texts, [
      for (final b in withRaw) utf8.decode(b),
    ]);
    final ids = store.queryIdsWithMore(filter).ids;
    expect([
      for (final id in ids) store.bytesByIds([id])[id],
    ], withRaw);
    // Fallback: raw NULL is assembled by printf, same bytes.
    store.prepared.executePrepared('UPDATE events SET raw = NULL', []);
    expect(bytes(), withRaw);
    // Backfill: "old" database (user_version 4) on reopening.
    store.prepared.executePrepared('PRAGMA user_version = 4', []);
    store.close();
    store = SqliteStore.open(path, const RelayConfig(databaseRaw: true));
    addTearDown(store.close);
    final nulls = store.prepared
        .selectPrepared(
          'SELECT count(*) AS c FROM events WHERE raw IS NULL',
          [],
        )
        .first['c'];
    expect(nulls, 0);
    expect(bytes(), withRaw);
  });

  test(
    'raw=false (default): no fill, same bytes; toggle clears/refills',
    () async {
      final dir = await Directory.systemTemp.createTemp('raw_off');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/relay.db';
      final author = hexFrom('autor-raw-off');
      final events = <Event>[
        for (var i = 0; i < 3; i++)
          Event(
            id: hexFrom('raw-off-$i'),
            pubkey: author,
            createdAt: 1700000000 + i,
            kind: 1,
            tags: [
              ['t', 'tema'],
            ],
            content: 'contenido $i ñandú',
            sig: hexFrom('sig-off-$i') + hexFrom('sig2-off-$i'),
          ),
      ];
      final filter = [
        Filter({
          'kinds': [1],
          'limit': 100,
        }),
      ];
      int rawCount(SqliteStore a, String cond) =>
          a.prepared
                  .selectPrepared(
                    'SELECT count(*) AS c FROM events WHERE raw IS $cond',
                    [],
                  )
                  .first['c']
              as int;

      // Default: inserts leave raw NULL, bytes assembled.
      var store = SqliteStore.open(path);
      for (final e in events) {
        expect(store.save(e), isTrue);
      }
      expect(rawCount(store, 'NOT NULL'), 0);
      final withoutRaw = [
        for (final e in store.queryBytesWithMore(filter).events) e.bytes,
      ];
      expect(withoutRaw.length, events.length);
      store.close();

      // raw=true on reopen backfills; same bytes.
      store = SqliteStore.open(path, const RelayConfig(databaseRaw: true));
      expect(rawCount(store, 'NULL'), 0);
      expect([
        for (final e in store.queryBytesWithMore(filter).events) e.bytes,
      ], withoutRaw);
      store.close();

      // Back to the default: column cleared, same bytes.
      store = SqliteStore.open(path);
      addTearDown(store.close);
      expect(rawCount(store, 'NOT NULL'), 0);
      expect([
        for (final e in store.queryBytesWithMore(filter).events) e.bytes,
      ], withoutRaw);
    },
  );

  test('TOML [database] raw: default false, true, alias, invalid', () async {
    final dir = await Directory.systemTemp.createTemp('raw_toml');
    addTearDown(() => dir.delete(recursive: true));
    (RelayConfig, List<String>) load(String toml) {
      final f = File('${dir.path}/relay.toml')..writeAsStringSync(toml);
      return RelayConfig.load(path: f.path, environment: const {});
    }

    expect(load('[database]\n').$1.databaseRaw, isFalse);
    expect(load('[database]\nraw = false\n').$1.databaseRaw, isFalse);
    expect(load('[database]\nraw = true\n').$1.databaseRaw, isTrue);
    expect(load('[base_de_datos]\ncrudo = true\n').$1.databaseRaw, isTrue);
    final (bad, warnings) = load('[database]\nraw = "si"\n');
    expect(bad.databaseRaw, isFalse);
    expect(warnings.join(' '), contains('raw'));
  });
}
