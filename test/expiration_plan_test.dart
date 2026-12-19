/// The NIP-40 expiration condition in every filter query
/// must not let SQLite pick the MULTI-INDEX OR over
/// idx_events_expiration: with a small LIMIT on a broad
/// filter it materialized every row and sorted with a temp
/// B-tree (~5,990 us for latest_1 over 13,000 events in
/// process) instead of walking idx_events_created and
/// stopping at the limit (~20 us). The unary `+` in
/// sql_query.dart keeps that term non-indexable; these
/// tests pin both the plan and the semantics (an expired
/// event still in the table is never served, a live one
/// with a future expiration is).
library;

import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sql_query.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hex(int n, int len) {
  final b = StringBuffer();
  var x = n * 2654435761 & 0xffffffff;
  while (b.length < len) {
    x = (x * 1664525 + 1013904223) & 0xffffffff;
    b.write(x.toRadixString(16).padLeft(8, '0'));
  }
  return b.toString().substring(0, len);
}

void main() {
  test('broad limit 1 walks the date index, expired never served', () async {
    final dir = await Directory.systemTemp.createTemp('ndart_exp_plan');
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(() {
      store.close();
      dir.deleteSync(recursive: true);
    });
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (var i = 0; i < 300; i++) {
      store.save(Event(
        id: hex(i + 1, 64),
        pubkey: hex(100000 + i % 20, 64),
        createdAt: now - 10000 + i,
        kind: 1,
        tags: const [],
        content: 'nota $i',
        sig: hex(i + 900000, 128),
      ));
    }
    // Newest of all, but already expired and still in the
    // table (inserted directly, bypassing the purge): the
    // SQL condition alone must keep it out.
    final expiredId = hex(777001, 64);
    store.db.execute(
        'INSERT INTO events (id, pubkey, created_at, kind, tags, '
        'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
        [
          expiredId,
          hex(5, 64),
          now + 100,
          '[]',
          'vencida',
          hex(6, 128),
          now - 10,
        ]);
    // Second newest, expires in the future: served.
    final liveId = hex(777002, 64);
    store.db.execute(
        'INSERT INTO events (id, pubkey, created_at, kind, tags, '
        'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
        [
          liveId,
          hex(5, 64),
          now + 50,
          '[]',
          'vigente',
          hex(7, 128),
          now + 3600,
        ]);

    final latest1 = store.queryIdsWithMore([
      Filter({'limit': 1})
    ]);
    expect(latest1.ids, [liveId]);
    final latest5 = store.queryIdsWithMore([
      Filter({'limit': 5})
    ]);
    expect(latest5.ids.first, liveId);
    expect(latest5.ids, isNot(contains(expiredId)));
    expect(store.totalCount, 301);

    // The plan of the broad small-limit shape: date index
    // walk, never the MULTI-INDEX OR over expiration.
    final q = filterToSql(Filter({'limit': 1}));
    final plan = store.db
        .select(
            'EXPLAIN QUERY PLAN SELECT events.id, events.created_at '
            'FROM events WHERE ${q.where} '
            'ORDER BY created_at DESC, id ASC LIMIT ?',
            [...q.params, 2])
        .map((r) => r.values.last.toString())
        .join('\n');
    expect(plan, isNot(contains('MULTI-INDEX OR')), reason: plan);
    expect(plan, contains('idx_events_created'), reason: plan);
  });
}
