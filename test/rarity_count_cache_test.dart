// Rarity counts behind the tag path choice
// (driver_tag.dart) are cached under the database
// generation (sqlite_prepared.dart, boundedCount): the
// same count repeats without recounting while nothing
// was written, and any write -- on this connection or
// another one -- recounts, so the estimate never stays
// frozen at an old database state. The count only picks
// which side drives the query; both paths return the
// same rows either way.
import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/sqlite_prepared.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test('bounded count recounts after writes on any connection', () async {
    final dir = await Directory.systemTemp.createTemp('relay_rarity_cache');
    final path = '${dir.path}/relay.db';
    final store = SqliteStore.open(path);
    final prepared = PreparedStatements(store.db);
    const sql =
        'SELECT count(*) AS c FROM '
        '(SELECT 1 FROM events WHERE kind IN (?) AND 1 LIMIT 1025)';
    int countKind1() => prepared.boundedCount(sql, [1]);

    final ana = NostrKeys.generate();
    var ts = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 1000;
    Event note(String text, {int kind = 1}) =>
        Event.create(ana, kind: kind, content: text, createdAt: ts++);

    expect(countKind1(), 0);
    expect(countKind1(), 0); // repeated: cache
    store.save(note('uno'));
    expect(countKind1(), 1); // own write recounts
    expect(countKind1(), 1);
    store.save(note('otra clase', kind: 7));
    expect(countKind1(), 1); // write, same count

    // A write through another connection moves
    // data_version and recounts too.
    final other = sqlite3.open(path);
    other.execute(
      'INSERT INTO events (id, pubkey, created_at, kind, tags, '
      'content, sig) VALUES (?, ?, ?, 1, ?, ?, ?)',
      ['f' * 64, ana.publicKey, ts++, '[]', 'ajena', 'e' * 128],
    );
    other.close();
    expect(countKind1(), 2);
    expect(countKind1(), 2);
    prepared.close();
    store.close();
    await dir.delete(recursive: true);
  });

  test('tag query stays exact as the rest grows past the tag', () async {
    final dir = await Directory.systemTemp.createTemp('relay_rarity_flip');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final ana = NostrKeys.generate();
    var ts = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 10000;
    Event note(
      String text, {
      int kind = 1,
      List<List<String>> tags = const [],
    }) => Event.create(
      ana,
      kind: kind,
      content: text,
      tags: tags,
      createdAt: ts++,
    );

    // Common tag, rare rest (kinds[7] has two events, one
    // tagged): events drives.
    final tagged7 = note(
      'siete con tag',
      kind: 7,
      tags: [
        ['t', 'topic'],
      ],
    );
    store.save(tagged7);
    store.save(note('siete sin tag', kind: 7));
    for (var i = 0; i < 30; i++) {
      store.save(
        note(
          'nota $i',
          tags: [
            ['t', 'topic'],
          ],
        ),
      );
    }
    List<String> query() => [
      for (final e in store.queryBytesWithMore([
        Filter({
          'kinds': [7],
          '#t': ['topic'],
          'limit': 10,
        }),
      ]).events)
        e.id,
    ];
    expect(query(), [tagged7.id]);
    expect(query(), [tagged7.id]); // repeated: cached estimate

    // The rest grows dense and a newer tagged kind 7
    // lands: the estimate recounts and the reply is the
    // fresh one, newest first.
    for (var i = 0; i < 40; i++) {
      store.save(note('relleno $i', kind: 7));
    }
    final newer7 = note(
      'siete nuevo',
      kind: 7,
      tags: [
        ['t', 'topic'],
      ],
    );
    store.save(newer7);
    expect(query(), [newer7.id, tagged7.id]);
    store.close();
    await dir.delete(recursive: true);
  });
}
