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

  // Several exact authors pick (id, created_at) first and
  // read the payload only for the survivors
  // (sqlite_queries.dart, byPicked): the rows, order, cut
  // and `more` hint must stay exactly as the flat query
  // answered, private kinds included. The hundred-plus
  // ids shape stays flat and must answer the same.
  test('many authors / many ids picked: same rows, order, gate', () async {
    final dir = await Directory.systemTemp.createTemp('picked_in');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    final seeded = <Event>[];
    void save(Event e) {
      seeded.add(e);
      store.save(e);
    }

    // Three authors, created_at ties across them, plus
    // other authors who must not leak in.
    for (var i = 0; i < 150; i++) {
      save(ev('picked-$i', 'author-${i % 3}', 1, 1700000000 + i ~/ 3));
    }
    for (var i = 0; i < 30; i++) {
      save(ev('picked-other-$i', 'other', 1, 1700001000 + i));
    }
    // A private kind-4 from author-0 to author-1, newest
    // of all: anonymous must never see it, either party
    // must, through both the authors and the ids shape.
    final dm = Event(
      id: hexOf('picked-dm'),
      pubkey: hexOf('author-0'),
      createdAt: 1700002000,
      kind: 4,
      tags: [
        ['p', hexOf('author-1')],
      ],
      content: 'secret',
      sig: hexOf('sig-dm') + hexOf('sig2-dm'),
    );
    save(dm);

    List<Event> expected(bool Function(Event) keep, int limit) {
      final all = seeded.where(keep).toList()
        ..sort((a, b) {
          final c = b.createdAt.compareTo(a.createdAt);
          return c != 0 ? c : a.id.compareTo(b.id);
        });
      return all.take(limit).toList();
    }

    final authors = [hexOf('author-0'), hexOf('author-1'), hexOf('author-2')];
    final byAuthors = store.queryBytesWithMore([
      Filter({
        'authors': authors,
        'kinds': [1],
        'limit': 100
      })
    ]);
    expect([
      for (final e in byAuthors.events) e.id
    ], [
      for (final e
          in expected((e) => authors.contains(e.pubkey) && e.kind == 1, 100))
        e.id
    ]);
    expect(byAuthors.hasMore, isTrue);
    final byAuthorsAll = store.queryBytesWithMore([
      Filter({
        'authors': authors,
        'kinds': [1],
        'limit': 500
      })
    ]);
    expect(byAuthorsAll.events.length, 150);
    expect(byAuthorsAll.hasMore, isFalse);

    // The private gate inside the picked inner query.
    expect(
        store.queryBytesWithMore([
          Filter({
            'authors': authors,
            'kinds': [4],
            'limit': 10
          })
        ]).events,
        isEmpty);
    expect([
      for (final e in store.queryBytesWithMore([
        Filter({
          'authors': authors,
          'kinds': [4],
          'limit': 10
        })
      ], authenticated: {
        hexOf('author-1')
      }).events)
        e.id
    ], [
      dm.id
    ]);

    // A hundred-plus ids with duplicates and nonexistent
    // ones mixed in, cut by the limit.
    final wanted = [
      for (var i = 0; i < 120; i++) hexOf('picked-$i'),
      hexOf('picked-0'),
      hexOf('picked-absent'),
      dm.id,
    ];
    final byIds = store.queryBytesWithMore([
      Filter({'ids': wanted, 'limit': 100})
    ]);
    expect([
      for (final e in byIds.events) e.id
    ], [
      for (final e
          in expected((e) => wanted.contains(e.id) && e.kind == 1, 100))
        e.id
    ]);
    expect(byIds.hasMore, isTrue);
    final byIdsAuth = store.queryBytesWithMore([
      Filter({'ids': wanted, 'limit': 500})
    ], authenticated: {
      hexOf('author-1')
    });
    expect(byIdsAuth.events.first.id, dm.id);
    expect(byIdsAuth.events.length, 121);
    expect(byIdsAuth.hasMore, isFalse);
  });
}
