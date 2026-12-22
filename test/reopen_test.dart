/// Reopening an already migrated database (sqlite_schema.dart): the
/// NIP-40 `expiration` backfill is a one-time migration
/// (`user_version` 2) and not a scan of `events` on every
/// startup (banco/bench_apertura.dart). An old database without the
/// column is still backfilled, expired is purged and
/// tags are indexed (migration 1, which runs first).
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/filter.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

String hexFrom(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test(
    'old database without expiration: backfill, purge and tags on open',
    () async {
      final dir = await Directory.systemTemp.createTemp('reopen');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/vieja.db';
      // Schema from before the expiration column and
      // event_tags, user_version 0.
      final db = sqlite3.open(path);
      db.execute(
        'CREATE TABLE events (id TEXT PRIMARY KEY, '
        'pubkey TEXT NOT NULL, created_at INTEGER NOT NULL, '
        'kind INTEGER NOT NULL, tags TEXT NOT NULL, '
        'content TEXT NOT NULL, sig TEXT NOT NULL)',
      );
      void row(String id, String tags, String content) {
        db.execute('INSERT INTO events VALUES (?, ?, 1700000000, 1, ?, ?, ?)', [
          hexFrom(id),
          hexFrom('autor'),
          tags,
          content,
          hexFrom('sig-$id') + hexFrom('sig2-$id'),
        ]);
      }

      row('vencida', '[["expiration","1700000100"]]', 'vencida');
      row('futura', '[["expiration","4102444800"],["t","nostr"]]', 'futura');
      row('comun', '[["t","nostr"]]', 'comun');
      db.close();

      final store = SqliteStore.open(path);
      // The expired one was backfilled and purged; the other two remain.
      expect(store.totalCount, 2);
      final contents = [
        for (final e in store.query([
          Filter({
            '#t': ['nostr'],
          }),
        ]))
          e.content,
      ];
      expect(contents, containsAll(['futura', 'comun']));
      // The future one carries the column populated from the tag.
      final exp = store.db.select(
        'SELECT expiration FROM events WHERE id = ?',
        [hexFrom('futura')],
      );
      expect(exp.first['expiration'], 4102444800);
      final version = store.db.select('PRAGMA user_version').first.values.first;
      // 1 tags, 2 expiration, 3 event_tags.created_at,
      // 4 indexes with expiration, 6 pubkey index with kind,
      // 7 FTS excludes encrypted kinds,
      // 8 partial expiration index.
      // 5 (raw column) only goes up with [database] raw = true
      // (the default is false), and 6 passing over it does not
      // mask it: migrateRaw fills any NULL raw whenever it is
      // turned on, at any version from 5 up.
      expect(version, 8);
      final indexSql =
          store.db
                  .select(
                    "SELECT sql FROM sqlite_master WHERE name = "
                    "'idx_events_pubkey_created'",
                  )
                  .first['sql']
              as String;
      expect(indexSql, contains('expiration, kind'));
      store.close();

      // Reopening: no re-backfill. A row entering through
      // save already carries the column; if something leaves it NULL from
      // outside, startup does not scan the table again.
      final raw = sqlite3.open(path);
      raw.execute('UPDATE events SET expiration = NULL WHERE id = ?', [
        hexFrom('futura'),
      ]);
      raw.close();
      final reopened = SqliteStore.open(path);
      final exp2 = reopened.db.select(
        'SELECT expiration FROM events WHERE id = ?',
        [hexFrom('futura')],
      );
      expect(exp2.first['expiration'], isNull);
      expect(reopened.totalCount, 2);
      reopened.close();

      // A database from before migration 6 (pubkey index
      // without kind, user_version 5) gets the index rebuilt
      // on open and counts by author and kind exactly as
      // before.
      final old = sqlite3.open(path);
      old.execute('DROP INDEX idx_events_pubkey_created');
      old.execute(
        'CREATE INDEX idx_events_pubkey_created '
        'ON events(pubkey, created_at DESC, id ASC, expiration)',
      );
      old.execute('PRAGMA user_version = 5');
      old.close();
      final migrated = SqliteStore.open(path);
      final rebuiltSql =
          migrated.db
                  .select(
                    "SELECT sql FROM sqlite_master WHERE name = "
                    "'idx_events_pubkey_created'",
                  )
                  .first['sql']
              as String;
      expect(rebuiltSql, contains('expiration, kind'));
      expect(migrated.db.select('PRAGMA user_version').first.values.first, 8);
      expect(
        migrated.count([
          Filter({
            'authors': [hexFrom('autor')],
            'kinds': [1],
          }),
        ]),
        2,
      );
      expect(
        migrated.count([
          Filter({
            'authors': [hexFrom('autor')],
            'kinds': [7],
          }),
        ]),
        0,
      );
      migrated.close();
    },
  );
}
