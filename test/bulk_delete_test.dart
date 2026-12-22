/// Batch NIP-09 deletion (bench_borrado_masivo.dart): a kind 5
/// with hundreds of ids is applied with the same rules as one by
/// one —own and nonexistent ones fall/leave a tombstone, the 1059 wrap
/// p-tagged to whoever deletes falls, and a single foreign target
/// rejects everything without leaving tombstones or deleting anything—.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

String hexFrom(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(
  String name, {
  String author = 'autor',
  int kind = 1,
  int created = 1700000000,
  List<List<String>> tags = const [],
}) => Event(
  id: hexFrom('ev-$name'),
  pubkey: hexFrom(author),
  createdAt: created,
  kind: kind,
  tags: tags,
  content: name,
  sig: hexFrom('sig-$name') + hexFrom('sig2-$name'),
);

void main() {
  test('kind 5 with 600 ids: own and wrap fall, foreign rejects all', () async {
    final dir = await Directory.systemTemp.createTemp('bulk_delete');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    final own = [for (var i = 0; i < 600; i++) ev('propio-$i')];
    for (final e in own) {
      expect(store.save(e), isTrue);
    }
    // Gift wrap from a disposable key, p-tagged to the author.
    final wrap = ev(
      'wrap',
      author: 'descartable',
      kind: 1059,
      tags: [
        ['p', hexFrom('autor')],
      ],
    );
    expect(store.save(wrap), isTrue);
    final foreign = ev('ajeno', author: 'otro');
    expect(store.save(foreign), isTrue);

    Event deleted(List<String> ids) => ev(
      'borra-${ids.length}-${ids.first}',
      kind: 5,
      tags: [
        for (final id in ids) ['e', id],
      ],
    );

    // A foreign one in the batch: nothing is applied, no tombstones.
    final withForeign = deleted([
      for (final e in own) e.id,
      wrap.id,
      foreign.id,
      hexFrom('inexistente'),
    ]);
    expect(store.applyDeletion(withForeign), isNotNull);
    expect(store.isDeleted(own.first), isFalse);
    expect(store.save(own.first), isFalse); // still stored

    // Without the foreign one: own and wrap fall, tombstones remain.
    final withoutForeign = deleted([
      for (final e in own) e.id,
      wrap.id,
      hexFrom('inexistente'),
      own.first.id, // duplicate: idempotent
    ]);
    expect(store.applyDeletion(withoutForeign), isNull);
    expect(store.isDeleted(own.first), isTrue);
    expect(store.save(own.first), isFalse); // tombstone
    expect(store.save(wrap), isFalse); // recipient tombstone
    final remain = store.db
        .select('SELECT COUNT(*) AS c FROM events')
        .first['c'];
    expect(remain, 1); // only the foreign one
  });

  test('wrap 1059 with 1,200 p: the last tombstone blocks', () async {
    // isDeleted tests the p's in IN batches of 500
    // (bench_wrap_borrado.dart): the tombstone may be in
    // any batch and a p without tombstone does not block.
    final dir = await Directory.systemTemp.createTemp('wrap_many_p');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    Event wrap(String name, String last) => ev(
      name,
      author: 'descartable',
      kind: 1059,
      tags: [
        for (var i = 0; i < 1199; i++) ['p', hexFrom('dest-$i')],
        ['p', hexFrom(last)],
      ],
    );
    final free = wrap('wrap-libre', 'dest-ultimo');
    expect(store.isDeleted(free), isFalse);
    expect(store.save(free), isTrue);

    final deleted = wrap('wrap-borrado', 'dest-que-borro');
    expect(store.save(deleted), isTrue);
    final kind5 = ev(
      'borra-wrap',
      author: 'dest-que-borro',
      kind: 5,
      tags: [
        ['e', deleted.id],
      ],
    );
    expect(store.applyDeletion(kind5), isNull);
    expect(store.isDeleted(deleted), isTrue);
    expect(store.save(deleted), isFalse); // does not resurrect
    expect(store.isDeleted(free), isFalse); // other wrap, no tombstone
  });

  test('kind 5 with repeated and distinct coordinates: the requested '
      'ones fall and only those', () async {
    // Deduplicated `a` coordinates and candidates per batch
    // (bench_borrado_coords.py): semantics are the one-by-one ones.
    final dir = await Directory.systemTemp.createTemp('coords_delete');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final author = hexFrom('autor');
    String coord(int kind, String d) => '$kind:$author:$d';

    final article = ev(
      'articulo',
      kind: 30023,
      tags: [
        ['d', 'art-1'],
      ],
    );
    final otherArticle = ev(
      'otro-articulo',
      kind: 30023,
      tags: [
        ['d', 'art-2'],
      ],
    );
    // First `d` wins: this one is identified by 'art-9', not by
    // the second 'art-1'.
    final doubleD = ev(
      'doble-d',
      kind: 30023,
      tags: [
        ['d', 'art-9'],
        ['d', 'art-1'],
      ],
    );
    final withoutD = ev('sin-d', kind: 30023);
    final profile = ev('perfil', kind: 0);
    final future = ev(
      'futuro',
      kind: 30023,
      created: 1700000100,
      tags: [
        ['d', 'art-3'],
      ],
    );
    for (final e in [
      article,
      otherArticle,
      doubleD,
      withoutD,
      profile,
      future,
    ]) {
      expect(store.save(e), isTrue, reason: e.content);
    }

    final kind5 = ev(
      'borra-coords',
      kind: 5,
      tags: [
        for (var i = 0; i < 600; i++) ['a', coord(30023, 'art-1')],
        ['a', coord(30023, '')], // withoutD (and no other)
        ['a', coord(30023, 'art-3')], // future: created later, does not fall
        ['a', coord(0, 'lo-que-sea')], // replaceable: d does not identify
        ['a', coord(1, 'art-2')], // regular kind: no coordinate deletion
      ],
    );
    expect(store.applyDeletion(kind5), isNull);
    // Re-applying the same kind 5 (duplicate) is idempotent.
    expect(store.applyDeletion(kind5), isNull);

    final remain = {
      for (final f in store.db.select('SELECT id FROM events'))
        f['id'] as String,
    };
    expect(remain, {otherArticle.id, doubleD.id, future.id});
    // Tombstones: what was deleted by coordinate does not resurrect with an old
    // date; one dated after the tombstone can enter
    // (it is already stored, so saving gives duplicate, but it is not
    // deleted).
    expect(store.isDeleted(article), isTrue);
    expect(store.isDeleted(withoutD), isTrue);
    expect(store.isDeleted(profile), isTrue);
    expect(store.isDeleted(future), isFalse);
    expect(store.isDeleted(otherArticle), isFalse);
  });
}
