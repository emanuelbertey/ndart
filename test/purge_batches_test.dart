// NIP-40 purge in batches: with many expired in the database,
// a query purges only expiredPurgeBatch and the remaining
// expired is neither served nor counted (the WHERE filters the
// expiration), instead of blocking the thread purging everything
// (external bench).
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/limits.dart' show expiredPurgeBatch;
import 'package:test/test.dart';

void main() {
  test(
    'unpurged expired are neither served nor counted; purge per batch',
    () async {
      final dir = await Directory.systemTemp.createTemp('relay_purge_batches');
      addTearDown(() => dir.delete(recursive: true));
      final store = SqliteStore.open('${dir.path}/relay.db');
      addTearDown(store.close);
      final db = store.db;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      // Direct seeding: save() rejects the already expired, and here
      // a database with expired waiting for purge is needed, as
      // left after a mass expiration.
      // Each call below purges one batch: expired remain
      // in the database until the end of the test.
      const expired = expiredPurgeBatch * 6;
      db.execute('BEGIN');
      final ins = db.prepare(
        'INSERT INTO events '
        '(id, pubkey, created_at, kind, tags, content, sig, expiration) '
        'VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
      );
      for (var i = 0; i < expired; i++) {
        ins.execute([
          i.toRadixString(16).padLeft(64, '0'),
          'ab' * 32,
          now - 1000 + i,
          '[["expiration","${now - 10}"]]',
          'vencido $i',
          'ef' * 64,
          now - 10,
        ]);
      }
      ins.execute(['f' * 64, 'ab' * 32, now, '[]', 'vivo', 'ef' * 64, null]);
      ins.close();
      db.execute('COMMIT');

      int inDb() =>
          db.select('SELECT COUNT(*) AS c FROM events').first['c'] as int;
      expect(inDb(), expired + 1);

      // The query serves only the live one and purges one batch.
      final ids = store.queryIdsWithMore([
        Filter({
          'kinds': [1],
          'limit': 10,
        }),
      ]).ids;
      expect(ids, ['f' * 64]);
      expect(inDb(), expired + 1 - expiredPurgeBatch);

      // COUNT and count also do not count unpurged expired.
      expect(
        store.count([
          Filter({
            'kinds': [1],
          }),
        ]),
        1,
      );
      expect(store.totalCount, 1);

      // Negentropy records: only the live one.
      final records = store.records(
        Filter({
          'kinds': [1],
        }),
        limit: 10,
      );
      expect(records.map((r) => r.$2), ['f' * 64]);

      // textsByIds does not revive an expired still in the database.
      final expiredInBase =
          db
                  .select(
                    'SELECT id FROM events WHERE expiration IS NOT NULL LIMIT 1',
                  )
                  .first['id']
              as String;
      expect(store.textsByIds([expiredInBase, 'f' * 64]).keys, ['f' * 64]);

      // The unlimited purge (opening) does empty all expired.
      store.purgeExpired();
      expect(inDb(), 1);
    },
  );
  test('with no near expiration the query skips the purge probe; '
      'a store-saved event still expires and is purged', () async {
    final dir = await Directory.systemTemp.createTemp('relay_purge_memory');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final db = store.db;
    final author = NostrKeys.generate();
    int now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
    int inDb() =>
        db.select('SELECT COUNT(*) AS c FROM events').first['c'] as int;
    List<String> ids() => store.queryIdsWithMore([
      Filter({
        'kinds': [1],
        'limit': 10,
      }),
    ]).ids;

    final eternal = Event.create(author, kind: 1, content: 'eternal');
    expect(store.save(eternal), isTrue);
    expect(ids(), [eternal.id]);

    // An expired row seeded directly on this connection moves
    // total_changes: the query probes and purges it, as before
    // the memory.
    db.execute(
      'INSERT INTO events (id, pubkey, created_at, kind, tags, '
      'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
      [
        'd' * 64,
        author.publicKey,
        now() - 100,
        '[["expiration","${now() - 10}"]]',
        'direct expired',
        'ef' * 64,
        now() - 10,
      ],
    );
    expect(ids(), [eternal.id]);
    expect(inDb(), 1, reason: 'total_changes gave away the direct seed');

    // An expired row from another connection is never served
    // (the WHERE filters it) and its physical cleanup waits
    // for the memory refresh (one-minute cap) or an explicit
    // purge, which always probes.
    final other = SqliteStore.open('${dir.path}/relay.db');
    other.db.execute(
      'INSERT INTO events (id, pubkey, created_at, kind, tags, '
      'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
      [
        'c' * 64,
        author.publicKey,
        now() - 100,
        '[["expiration","${now() - 10}"]]',
        'foreign expired',
        'ef' * 64,
        now() - 10,
      ],
    );
    other.close();
    expect(ids(), [eternal.id]);
    expect(inDb(), 2, reason: 'probe skipped: nothing due per memory');
    expect(store.purgeExpired(), 1);
    expect(inDb(), 1);

    // A store-saved event lowers the memory as it lands: once
    // it expires, the first query purges it from SQLite.
    final expires = now() + 1;
    final ephemeral = Event.create(
      author,
      kind: 1,
      content: 'ephemeral',
      tags: [
        ['expiration', '$expires'],
      ],
    );
    expect(store.save(ephemeral), isTrue);
    expect(ids(), containsAll([eternal.id, ephemeral.id]));
    final waitMs =
        (expires + 1) * 1000 - DateTime.now().millisecondsSinceEpoch + 300;
    if (waitMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: waitMs));
    }
    expect(ids(), [eternal.id]);
    expect(inDb(), 1, reason: 'expired purged by the query');
  });
}
