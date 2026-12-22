/// Partial expiration index (sqlite_schema.dart
/// migratePartialExpirationIndex): only events that
/// actually expire carry an index entry, and the purge
/// still enters through it.
library;

import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

void main() {
  test('expiration index is partial and the purge uses it', () async {
    final dir = await Directory.systemTemp.createTemp('exp_index');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    final sql =
        store.db
                .select(
                  "SELECT sql FROM sqlite_master "
                  "WHERE name = 'idx_events_expiration'",
                )
                .first
                .values
                .first
            as String;
    expect(sql, contains('WHERE expiration IS NOT NULL'));
    final plan = store.db
        .select(
          'EXPLAIN QUERY PLAN SELECT id FROM events '
          'WHERE expiration IS NOT NULL AND expiration < 1 LIMIT 10',
        )
        .map((r) => r.values.join(' '))
        .join('\n');
    expect(plan, contains('idx_events_expiration'));
    // An expiring event is still purged once due.
    final keys = NostrKeys.generate();
    final past = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    store.save(
      Event.create(
        keys,
        kind: 1,
        content: 'gone soon',
        createdAt: past - 60,
        tags: [
          ['expiration', '${past + 3600}'],
        ],
      ),
    );
    expect(store.purgeExpired(past + 7200), 1);
    store.close();
  });
}
