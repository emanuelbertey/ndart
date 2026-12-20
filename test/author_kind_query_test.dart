/// One exact author with at most one kind is forced onto
/// the pubkey index (sqlite_queries.dart): unforced, the
/// planner walked the (kind, created_at) index probing the
/// pubkey, so a feed for an author with few or no events of
/// that kind scanned every event of the kind. The rows,
/// order and `more` hint must stay exactly as before, and
/// the shapes left unforced (several kinds, ids) must keep
/// answering the same.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(String name, String author, int kind, int createdAt) => Event(
      id: hexOf(name),
      pubkey: hexOf(author),
      createdAt: createdAt,
      kind: kind,
      tags: const [],
      content: 'content $name',
      sig: hexOf('sig-$name') + hexOf('sig2-$name'),
    );

void main() {
  test('single author + one kind: same rows, order and hint', () async {
    final dir = await Directory.systemTemp.createTemp('author_kind');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    // Newer kind-1 events from other authors around the
    // target author's own, plus another kind of hers.
    for (var i = 0; i < 50; i++) {
      store.save(ev('other-$i', 'other-${i % 5}', 1, 1700001000 + i));
    }
    store.save(ev('mine-old', 'mine', 1, 1700000001));
    store.save(ev('mine-new', 'mine', 1, 1700002000));
    store.save(ev('mine-kind2', 'mine', 2, 1700003000));

    List<String> ids(Map<String, Object?> filter) => [
          for (final e in store.queryBytesWithMore([Filter(filter)]).events)
            e.id
        ];

    final one = store.queryBytesWithMore([
      Filter({
        'authors': [hexOf('mine')],
        'kinds': [1],
        'limit': 1,
      })
    ]);
    expect([for (final e in one.events) e.id], [hexOf('mine-new')]);
    expect(one.hasMore, isTrue);
    expect(
        ids({
          'authors': [hexOf('mine')],
          'kinds': [1],
          'limit': 10,
        }),
        [hexOf('mine-new'), hexOf('mine-old')]);
    // Author with no events of the kind, and no events at all.
    expect(
        ids({
          'authors': [hexOf('mine')],
          'kinds': [7],
          'limit': 10,
        }),
        isEmpty);
    expect(
        ids({
          'authors': [hexOf('nobody')],
          'kinds': [1],
          'limit': 10,
        }),
        isEmpty);
    // Shapes left unforced keep answering the same.
    expect(
        ids({
          'authors': [hexOf('mine')],
          'kinds': [1, 2],
          'limit': 10,
        }),
        [hexOf('mine-kind2'), hexOf('mine-new'), hexOf('mine-old')]);
    expect(
        ids({
          'ids': [hexOf('mine-old')],
          'authors': [hexOf('mine')],
          'kinds': [1],
        }),
        [hexOf('mine-old')]);
    expect(
        ids({
          'authors': [hexOf('mine')],
          'limit': 10,
        }),
        [hexOf('mine-kind2'), hexOf('mine-new'), hexOf('mine-old')]);
  });
}
