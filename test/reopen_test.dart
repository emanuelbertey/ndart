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
  test('old database without expiration: backfill, purge and tags on open', () async {
    final dir = await Directory.systemTemp.createTemp('reopen');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/vieja.db';
    // Schema from before the expiration column and
    // event_tags, user_version 0.
    final db = sqlite3.open(path);
    db.execute('CREATE TABLE events (id TEXT PRIMARY KEY, '
        'pubkey TEXT NOT NULL, created_at INTEGER NOT NULL, '
        'kind INTEGER NOT NULL, tags TEXT NOT NULL, '
        'content TEXT NOT NULL, sig TEXT NOT NULL)');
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
          '#t': ['nostr']
        })
      ]))
        e.content
    ];
    expect(contents, containsAll(['futura', 'comun']));
    // The future one carries the column populated from the tag.
    final exp = store.db.select(
        'SELECT expiration FROM events WHERE id = ?', [hexFrom('futura')]);
    expect(exp.first['expiration'], 4102444800);
    final version = store.db.select('PRAGMA user_version').first.values.first;
    // 1 tags, 2 expiration, 3 event_tags.created_at,
    // 4 indexes with expiration. 5 (raw column) only
    // goes up with [database] raw = true; the default is false.
    expect(version, 4);
    store.close();

    // Reopening: no re-backfill. A row entering through
    // save already carries the column; if something leaves it NULL from
    // outside, startup does not scan the table again.
    final raw = sqlite3.open(path);
    raw.execute(
        'UPDATE events SET expiration = NULL WHERE id = ?', [hexFrom('futura')]);
    raw.close();
    final reopened = SqliteStore.open(path);
    final exp2 = reopened.db.select(
        'SELECT expiration FROM events WHERE id = ?', [hexFrom('futura')]);
    expect(exp2.first['expiration'], isNull);
    expect(reopened.totalCount, 2);
    reopened.close();
  });
}
