/// One exact author is forced onto the pubkey index
/// (sqlite_queries.dart), with any number of kinds:
/// unforced with at most one kind, the planner walked the
/// (kind, created_at) index probing the pubkey, so a feed
/// for an author with few or no events of that kind
/// scanned every event of the kind, and with several
/// kinds each kind branch re-walked the author's rows or
/// stepped heads that lost the merge. The rows, order
/// and `more` hint must stay exactly as before, and the
/// shape left unforced (ids) must keep answering the
/// same.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/relay_config.dart';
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
      for (final e in store.queryBytesWithMore([Filter(filter)]).events) e.id,
    ];

    final one = store.queryBytesWithMore([
      Filter({
        'authors': [hexOf('mine')],
        'kinds': [1],
        'limit': 1,
      }),
    ]);
    expect([for (final e in one.events) e.id], [hexOf('mine-new')]);
    expect(one.hasMore, isTrue);
    expect(
      ids({
        'authors': [hexOf('mine')],
        'kinds': [1],
        'limit': 10,
      }),
      [hexOf('mine-new'), hexOf('mine-old')],
    );
    // Author with no events of the kind, and no events at all.
    expect(
      ids({
        'authors': [hexOf('mine')],
        'kinds': [7],
        'limit': 10,
      }),
      isEmpty,
    );
    expect(
      ids({
        'authors': [hexOf('nobody')],
        'kinds': [1],
        'limit': 10,
      }),
      isEmpty,
    );
    // Several kinds of one author ride the same walk.
    expect(
      ids({
        'authors': [hexOf('mine')],
        'kinds': [1, 2],
        'limit': 10,
      }),
      [hexOf('mine-kind2'), hexOf('mine-new'), hexOf('mine-old')],
    );
    expect(
      ids({
        'ids': [hexOf('mine-old')],
        'authors': [hexOf('mine')],
        'kinds': [1],
      }),
      [hexOf('mine-old')],
    );
    expect(
      ids({
        'authors': [hexOf('mine')],
        'limit': 10,
      }),
      [hexOf('mine-kind2'), hexOf('mine-new'), hexOf('mine-old')],
    );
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
        'limit': 100,
      }),
    ]);
    expect(
      [for (final e in byAuthors.events) e.id],
      [
        for (final e in expected(
          (e) => authors.contains(e.pubkey) && e.kind == 1,
          100,
        ))
          e.id,
      ],
    );
    expect(byAuthors.hasMore, isTrue);
    final byAuthorsAll = store.queryBytesWithMore([
      Filter({
        'authors': authors,
        'kinds': [1],
        'limit': 500,
      }),
    ]);
    expect(byAuthorsAll.events.length, 150);
    expect(byAuthorsAll.hasMore, isFalse);

    // The private gate inside the picked inner query.
    expect(
      store.queryBytesWithMore([
        Filter({
          'authors': authors,
          'kinds': [4],
          'limit': 10,
        }),
      ]).events,
      isEmpty,
    );
    expect(
      [
        for (final e
            in store
                .queryBytesWithMore(
                  [
                    Filter({
                      'authors': authors,
                      'kinds': [4],
                      'limit': 10,
                    }),
                  ],
                  authenticated: {hexOf('author-1')},
                )
                .events)
          e.id,
      ],
      [dm.id],
    );

    // A hundred-plus ids with duplicates and nonexistent
    // ones mixed in, cut by the limit.
    final wanted = [
      for (var i = 0; i < 120; i++) hexOf('picked-$i'),
      hexOf('picked-0'),
      hexOf('picked-absent'),
      dm.id,
    ];
    final byIds = store.queryBytesWithMore([
      Filter({'ids': wanted, 'limit': 100}),
    ]);
    expect(
      [for (final e in byIds.events) e.id],
      [
        for (final e in expected(
          (e) => wanted.contains(e.id) && e.kind == 1,
          100,
        ))
          e.id,
      ],
    );
    expect(byIds.hasMore, isTrue);
    final byIdsAuth = store.queryBytesWithMore(
      [
        Filter({'ids': wanted, 'limit': 500}),
      ],
      authenticated: {hexOf('author-1')},
    );
    expect(byIdsAuth.events.first.id, dm.id);
    expect(byIdsAuth.events.length, 121);
    expect(byIdsAuth.hasMore, isFalse);

    // The picked ids range: 153 ids cut at 100, with a
    // duplicate, an absent id and the DM mixed in.
    // Anonymous never sees the DM, its recipient does,
    // and kinds/since/until ride the inner query.
    final wantedMid = [
      for (var i = 0; i < 150; i++) hexOf('picked-$i'),
      hexOf('picked-0'),
      hexOf('picked-absent'),
      dm.id,
    ];
    final byIdsMid = store.queryBytesWithMore([
      Filter({'ids': wantedMid, 'limit': 100}),
    ]);
    expect(
      [for (final e in byIdsMid.events) e.id],
      [
        for (final e in expected(
          (e) => wantedMid.contains(e.id) && e.kind == 1,
          100,
        ))
          e.id,
      ],
    );
    expect(byIdsMid.hasMore, isTrue);
    final byIdsMidAuth = store.queryBytesWithMore(
      [
        Filter({'ids': wantedMid, 'limit': 100}),
      ],
      authenticated: {hexOf('author-1')},
    );
    expect(byIdsMidAuth.events.first.id, dm.id);
    expect(byIdsMidAuth.events.length, 100);
    final byIdsMidKinds = store.queryBytesWithMore([
      Filter({
        'ids': wantedMid,
        'kinds': [1],
        'since': 1700000010,
        'until': 1700000040,
        'limit': 10,
      }),
    ]);
    expect(
      [for (final e in byIdsMidKinds.events) e.id],
      [
        for (final e in expected(
          (e) =>
              wantedMid.contains(e.id) &&
              e.kind == 1 &&
              e.createdAt >= 1700000010 &&
              e.createdAt <= 1700000040,
          10,
        ))
          e.id,
      ],
    );
    expect(byIdsMidKinds.hasMore, isTrue);

    // The top of the picked ids range: 800 ids, most of
    // them absent, cut at 100. The inner query probes the
    // primary key per wanted id (json_each CROSS JOIN)
    // instead of walking the date index; same rows,
    // order, hint and private gate either way.
    final wantedBig = [
      for (var i = 0; i < 150; i++) hexOf('picked-$i'),
      for (var i = 0; i < 648; i++) hexOf('picked-absent-$i'),
      hexOf('picked-0'),
      dm.id,
    ];
    final byIdsBig = store.queryBytesWithMore([
      Filter({'ids': wantedBig, 'limit': 100}),
    ]);
    expect(
      [for (final e in byIdsBig.events) e.id],
      [
        for (final e in expected(
          (e) => wantedBig.contains(e.id) && e.kind == 1,
          100,
        ))
          e.id,
      ],
    );
    expect(byIdsBig.hasMore, isTrue);
    final byIdsBigAuth = store.queryBytesWithMore(
      [
        Filter({'ids': wantedBig, 'limit': 100}),
      ],
      authenticated: {hexOf('author-1')},
    );
    expect(byIdsBigAuth.events.first.id, dm.id);
    expect(byIdsBigAuth.events.length, 100);

    // The picked ids enter through json_each over a
    // hand-joined JSON array (sqlite_queries.dart):
    // since/until without kinds ride that inner query,
    // and a 64-char non-hex id (quote included) keeps
    // the flat IN path instead of breaking the array
    // literal -- same rows either way.
    final byIdsWindow = store.queryBytesWithMore([
      Filter({
        'ids': wantedBig,
        'since': 1700000010,
        'until': 1700000040,
        'limit': 10,
      }),
    ]);
    expect(
      [for (final e in byIdsWindow.events) e.id],
      [
        for (final e in expected(
          (e) =>
              wantedBig.contains(e.id) &&
              e.kind == 1 &&
              e.createdAt >= 1700000010 &&
              e.createdAt <= 1700000040,
          10,
        ))
          e.id,
      ],
    );
    expect(byIdsWindow.hasMore, isTrue);
    final wantedNonHex = [...wantedBig, '"${'z' * 63}'];
    final byIdsNonHex = store.queryBytesWithMore([
      Filter({'ids': wantedNonHex, 'limit': 100}),
    ]);
    expect(
      [for (final e in byIdsNonHex.events) e.id],
      [for (final e in byIdsBig.events) e.id],
    );
    expect(byIdsNonHex.hasMore, isTrue);

    // Many exact authors pick through json_each over a
    // hand-joined JSON array (sqlite_queries.dart), like
    // the ids: the three seeded authors among dozens of
    // absent ones, kinds and since/until riding the
    // inner query, the DM hidden from anonymous and
    // served to its recipient, and a 64-char non-hex
    // author (quote included) keeping the IN picked path
    // instead of breaking the array literal -- same
    // rows, order and hint either way.
    final manyAuthors = [
      ...authors,
      for (var i = 0; i < 67; i++) hexOf('absent-author-$i'),
    ];
    final byManyAuthors = store.queryBytesWithMore([
      Filter({
        'authors': manyAuthors,
        'kinds': [1],
        'limit': 100,
      }),
    ]);
    expect(
      [for (final e in byManyAuthors.events) e.id],
      [
        for (final e in expected(
          (e) => authors.contains(e.pubkey) && e.kind == 1,
          100,
        ))
          e.id,
      ],
    );
    expect(byManyAuthors.hasMore, isTrue);
    final byManyAuthorsWindow = store.queryBytesWithMore([
      Filter({
        'authors': manyAuthors,
        'since': 1700000010,
        'until': 1700000040,
        'limit': 10,
      }),
    ]);
    expect(
      [for (final e in byManyAuthorsWindow.events) e.id],
      [
        for (final e in expected(
          (e) =>
              authors.contains(e.pubkey) &&
              e.kind == 1 &&
              e.createdAt >= 1700000010 &&
              e.createdAt <= 1700000040,
          10,
        ))
          e.id,
      ],
    );
    expect(byManyAuthorsWindow.hasMore, isTrue);
    expect(
      store.queryBytesWithMore([
        Filter({
          'authors': manyAuthors,
          'kinds': [4],
          'limit': 10,
        }),
      ]).events,
      isEmpty,
    );
    expect(
      [
        for (final e
            in store
                .queryBytesWithMore(
                  [
                    Filter({
                      'authors': manyAuthors,
                      'kinds': [4],
                      'limit': 10,
                    }),
                  ],
                  authenticated: {hexOf('author-1')},
                )
                .events)
          e.id,
      ],
      [dm.id],
    );
    final byManyAuthorsNonHex = store.queryBytesWithMore([
      Filter({
        'authors': [...manyAuthors, '"${'z' * 63}'],
        'kinds': [1],
        'limit': 100,
      }),
    ]);
    expect(
      [for (final e in byManyAuthorsNonHex.events) e.id],
      [for (final e in byManyAuthors.events) e.id],
    );
    expect(byManyAuthorsNonHex.hasMore, isTrue);
  });

  // One author with several kinds walks the pubkey index
  // probing `kind IN (...)` instead of merging one branch
  // per kind (sqlite_queries.dart): same rows, order, cut
  // and hint as the brute-force answer, private kinds in
  // the list included.
  test('single author + several kinds: brute-force equivalence', () async {
    final dir = await Directory.systemTemp.createTemp('author_kinds');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    final seeded = <Event>[];
    void save(Event e) {
      seeded.add(e);
      store.save(e);
    }

    // The target author's kinds 1/6/7 interleaved with a
    // flood of another kind and created_at ties, other
    // authors' matching kinds around them, and a private
    // kind-4 from her to someone else, newest of all.
    const kinds = [1, 42, 6, 42, 7, 42];
    for (var i = 0; i < 180; i++) {
      save(
        ev('ak-mine-$i', 'mine', kinds[i % kinds.length], 1700000000 + i ~/ 2),
      );
      save(
        ev('ak-other-$i', 'other-${i % 7}', kinds[i % 3], 1700000000 + i ~/ 2),
      );
    }
    final dm = Event(
      id: hexOf('ak-dm'),
      pubkey: hexOf('mine'),
      createdAt: 1700001000,
      kind: 4,
      tags: [
        ['p', hexOf('other-0')],
      ],
      content: 'secret',
      sig: hexOf('sig-ak-dm') + hexOf('sig2-ak-dm'),
    );
    save(dm);

    List<String> expectedIds(
      List<int> wanted,
      int limit, {
      bool dmVisible = false,
      int? since,
      int? until,
    }) {
      final all =
          seeded
              .where(
                (e) =>
                    e.pubkey == hexOf('mine') &&
                    wanted.contains(e.kind) &&
                    (dmVisible || e.kind != 4) &&
                    (since == null || e.createdAt >= since) &&
                    (until == null || e.createdAt <= until),
              )
              .toList()
            ..sort((a, b) {
              final c = b.createdAt.compareTo(a.createdAt);
              return c != 0 ? c : a.id.compareTo(b.id);
            });
      return [for (final e in all.take(limit)) e.id];
    }

    void check(
      Map<String, Object?> filter,
      List<int> wanted,
      int limit, {
      Set<String> authenticated = const {},
      bool dmVisible = false,
      int? since,
      int? until,
    }) {
      final r = store.queryBytesWithMore([
        Filter(filter),
      ], authenticated: authenticated);
      final expected = expectedIds(
        wanted,
        limit,
        dmVisible: dmVisible,
        since: since,
        until: until,
      );
      expect([for (final e in r.events) e.id], expected);
      final total = expectedIds(
        wanted,
        100000,
        dmVisible: dmVisible,
        since: since,
        until: until,
      ).length;
      expect(r.hasMore, total > limit);
    }

    final mine = hexOf('mine');
    check(
      {
        'authors': [mine],
        'kinds': [1, 6, 7],
        'limit': 100,
      },
      [1, 6, 7],
      100,
    );
    check(
      {
        'authors': [mine],
        'kinds': [1, 6, 7],
        'limit': 10,
      },
      [1, 6, 7],
      10,
    );
    check(
      {
        'authors': [mine],
        'kinds': [7, 1],
        'limit': 500,
      },
      [7, 1],
      500,
    );
    // A kind she never writes in the list changes nothing.
    check(
      {
        'authors': [mine],
        'kinds': [1, 6, 7, 9735],
        'limit': 100,
      },
      [1, 6, 7, 9735],
      100,
    );
    // Private kind in the list: anonymous never sees it,
    // the author herself does.
    check(
      {
        'authors': [mine],
        'kinds': [1, 4],
        'limit': 100,
      },
      [1, 4],
      100,
    );
    check(
      {
        'authors': [mine],
        'kinds': [1, 4],
        'limit': 100,
      },
      [1, 4],
      100,
      authenticated: {mine},
      dmVisible: true,
    );
    check(
      {
        'authors': [mine],
        'kinds': [1, 6, 7],
        'since': 1700000040,
        'until': 1700000060,
        'limit': 100,
      },
      [1, 6, 7],
      100,
      since: 1700000040,
      until: 1700000060,
    );
    // Empty kinds and an absent author stay empty.
    check(
      {
        'authors': [mine],
        'kinds': <int>[],
        'limit': 100,
      },
      [],
      100,
    );
    expect(
      store.queryBytesWithMore([
        Filter({
          'authors': [hexOf('nobody')],
          'kinds': [1, 6, 7],
          'limit': 100,
        }),
      ]).events,
      isEmpty,
    );
  });

  // Present-author feed, one public kind: when the
  // wanted authors are most of the newest events, the
  // reply walks the kind's date index testing the
  // author set in Dart instead of scanning every match
  // slim (sqlite_queries.dart, _authorDateWalk). Rows,
  // order, cut and hint must stay brute-force exact on
  // the walk, on the probe declining (sparse/absent),
  // on the cap redo (density collapses below the
  // probe) and behind the private gate, which the walk
  // never takes.
  test('present authors date walk: brute-force equivalence', () async {
    final dir = await Directory.systemTemp.createTemp('author_walk');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final seeded = <Event>[];
    void save(Event e) {
      seeded.add(e);
      store.save(e);
    }

    Event tagged(
      String name,
      String author,
      int kind,
      int createdAt,
      List<List<String>> tags,
    ) => Event(
      id: hexOf(name),
      pubkey: hexOf(author),
      createdAt: createdAt,
      kind: kind,
      tags: tags,
      content: 'content $name',
      sig: hexOf('sig-$name') + hexOf('sig2-$name'),
    );

    // 100 wanted authors writing most of the kind-1
    // feed, ties included, a few other authors and
    // another kind around them, one wanted note already
    // expired at the very top and one expiring later.
    final wanted = [for (var i = 0; i < 100; i++) hexOf('walk-a$i')];
    for (var i = 0; i < 600; i++) {
      save(ev('walk-$i', 'walk-a${i % 100}', 1, 1700000000 + i ~/ 3));
      if (i % 10 == 0) {
        save(
          ev('walk-other-$i', 'walk-other-${i % 7}', 1, 1700000000 + i ~/ 3),
        );
      }
      if (i % 25 == 0) {
        save(ev('walk-kind7-$i', 'walk-a${i % 100}', 7, 1700000000 + i ~/ 3));
      }
    }
    save(
      tagged('walk-expired', 'walk-a0', 1, 1700001000, [
        ['expiration', '${now - 60}'],
      ]),
    );
    save(
      tagged('walk-expiring', 'walk-a1', 1, 1700000999, [
        ['expiration', '${now + 3600}'],
      ]),
    );
    // A kind-4 DM from a wanted author to another one,
    // newest of all: the walk must never serve it.
    save(
      tagged('walk-dm', 'walk-a0', 4, 1700002000, [
        ['p', wanted[1]],
      ]),
    );

    List<String> expectedIds(
      List<String> authors,
      List<int> kinds,
      int limit, {
      int? since,
      int? until,
      bool dmVisible = false,
    }) {
      final authorSet = authors.toSet();
      final all =
          seeded
              .where(
                (e) =>
                    authorSet.contains(e.pubkey) &&
                    kinds.contains(e.kind) &&
                    (dmVisible || e.kind != 4) &&
                    !e.tags.any(
                      (t) =>
                          t.length > 1 &&
                          t[0] == 'expiration' &&
                          int.parse(t[1]) < now,
                    ) &&
                    (since == null || e.createdAt >= since) &&
                    (until == null || e.createdAt <= until),
              )
              .toList()
            ..sort((a, b) {
              final c = b.createdAt.compareTo(a.createdAt);
              return c != 0 ? c : a.id.compareTo(b.id);
            });
      return [for (final e in all.take(limit)) e.id];
    }

    void check(
      List<String> authors,
      List<int> kinds,
      int limit, {
      int? since,
      int? until,
      Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      bool dmVisible = false,
    }) {
      final r = store.queryBytesWithMore(
        [
          Filter({
            'authors': authors,
            'kinds': kinds,
            'limit': limit,
            if (since != null) 'since': since,
            if (until != null) 'until': until,
          }),
        ],
        authenticated: authenticated,
        hideGroups: hideGroups,
      );
      expect(
        [for (final e in r.events) e.id],
        expectedIds(
          authors,
          kinds,
          limit,
          since: since,
          until: until,
          dmVisible: dmVisible,
        ),
      );
      final total = expectedIds(
        authors,
        kinds,
        100000,
        since: since,
        until: until,
        dmVisible: dmVisible,
      ).length;
      expect(r.hasMore, total > limit);
    }

    // Dense walk, the cut and the extra row, both sides
    // of the walk's limit floor.
    check(wanted, [1], 100);
    check(wanted, [1], 20);
    check(wanted, [1], 19);
    check(wanted, [1], 500);
    // Bounds ride the walk index range.
    check(wanted, [1], 50, since: 1700000100, until: 1700000150);
    check(wanted, [1], 50, until: 1700000010);
    // Sparse subset: the probe declines, picked answers.
    check(
      [
        ...wanted.sublist(0, 5),
        for (var i = 0; i < 65; i++) hexOf('walk-sparse$i'),
      ],
      [1],
      50,
    );
    // Absent authors beside present ones, and all absent.
    check(
      [...wanted, for (var i = 0; i < 100; i++) hexOf('walk-absent$i')],
      [1],
      50,
    );
    check([for (var i = 0; i < 100; i++) hexOf('walk-absent$i')], [1], 50);
    // Private kind: anonymous never, recipient yes.
    check(wanted, [4], 50);
    check(wanted, [4], 50, authenticated: {wanted[1]}, dmVisible: true);
    // Hidden groups named: the walk declines, same rows.
    check(wanted, [1], 50, hideGroups: {hexOf('walk-group')});
  });

  // Density collapse: the newest events are the wanted
  // authors' (the probe passes) but a long stretch of
  // other authors follows before enough matches fill
  // the cut, so the capped walk gives up and the picked
  // path redoes the reply exactly.
  test('present authors date walk cap redo: exact rows', () async {
    final dir = await Directory.systemTemp.createTemp('author_walk_cap');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    final wanted = [for (var i = 0; i < 100; i++) hexOf('cap-a$i')];
    final seeded = <Event>[];
    void save(Event e) {
      seeded.add(e);
      store.save(e);
    }

    // Old wanted history, then 600 other-author notes,
    // then 40 newest wanted notes: limit 50 needs 51
    // matches, the walk cap is 408 candidates and the
    // other-author stretch alone passes it.
    for (var i = 0; i < 300; i++) {
      save(ev('cap-old-$i', 'cap-a${i % 100}', 1, 1700000000 + i));
    }
    for (var i = 0; i < 600; i++) {
      save(ev('cap-other-$i', 'cap-other-${i % 9}', 1, 1700001000 + i));
    }
    for (var i = 0; i < 40; i++) {
      save(ev('cap-new-$i', 'cap-a${i % 100}', 1, 1700002000 + i));
    }
    final all =
        seeded.where((e) => wanted.contains(e.pubkey) && e.kind == 1).toList()
          ..sort((a, b) {
            final c = b.createdAt.compareTo(a.createdAt);
            return c != 0 ? c : a.id.compareTo(b.id);
          });
    final r = store.queryBytesWithMore([
      Filter({
        'authors': wanted,
        'kinds': [1],
        'limit': 50,
      }),
    ]);
    expect(
      [for (final e in r.events) e.id],
      [for (final e in all.take(50)) e.id],
    );
    expect(r.hasMore, isTrue);
  });

  // Several kinds or none walk (created_at) testing the
  // kind per row; no kinds only walks with the private
  // switch off (gate '1'), a private kind in the list
  // never walks, and the probe counts only full
  // author+kind matches. Same brute-force exactness.
  test('present authors date walk several/no kinds: exact', () async {
    final dir = await Directory.systemTemp.createTemp('author_walk_multi');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final open = SqliteStore.open(
      '${dir.path}/relay.db',
      RelayConfig(privateEvents: false),
    );
    addTearDown(open.close);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final seeded = <Event>[];
    void save(Event e) {
      seeded.add(e);
      store.save(e);
    }

    Event tagged(
      String name,
      String author,
      int kind,
      int createdAt,
      List<List<String>> tags,
    ) => Event(
      id: hexOf(name),
      pubkey: hexOf(author),
      createdAt: createdAt,
      kind: kind,
      tags: tags,
      content: 'content $name',
      sig: hexOf('sig-$name') + hexOf('sig2-$name'),
    );

    // 100 wanted authors over kinds 1/6/7/9735, other
    // authors around them, an expired wanted note and a
    // kind-4 DM at the very top.
    final wanted = [for (var i = 0; i < 100; i++) hexOf('multi-a$i')];
    const cycle = [1, 6, 7, 9735];
    for (var i = 0; i < 900; i++) {
      save(
        ev(
          'multi-$i',
          'multi-a${i % 100}',
          cycle[(i + i ~/ 100) % 4],
          1700000000 + i ~/ 3,
        ),
      );
      if (i % 10 == 0) {
        save(
          ev(
            'multi-other-$i',
            'multi-other-${i % 7}',
            cycle[i % 4],
            1700000000 + i ~/ 3,
          ),
        );
      }
    }
    save(
      tagged('multi-expired', 'multi-a0', 1, 1700001000, [
        ['expiration', '${now - 60}'],
      ]),
    );
    save(
      tagged('multi-dm', 'multi-a0', 4, 1700002000, [
        ['p', wanted[1]],
      ]),
    );

    List<String> expectedIds(
      List<String> authors,
      List<int>? kinds,
      int limit, {
      int? since,
      int? until,
      bool dmVisible = false,
    }) {
      final authorSet = authors.toSet();
      final all =
          seeded
              .where(
                (e) =>
                    authorSet.contains(e.pubkey) &&
                    (kinds == null || kinds.contains(e.kind)) &&
                    (dmVisible || e.kind != 4) &&
                    !e.tags.any(
                      (t) =>
                          t.length > 1 &&
                          t[0] == 'expiration' &&
                          int.parse(t[1]) < now,
                    ) &&
                    (since == null || e.createdAt >= since) &&
                    (until == null || e.createdAt <= until),
              )
              .toList()
            ..sort((a, b) {
              final c = b.createdAt.compareTo(a.createdAt);
              return c != 0 ? c : a.id.compareTo(b.id);
            });
      return [for (final e in all.take(limit)) e.id];
    }

    void check(
      List<String> authors,
      List<int>? kinds,
      int limit, {
      int? since,
      int? until,
      Set<String> authenticated = const {},
      Set<String> hideGroups = const {},
      bool dmVisible = false,
      bool privateOff = false,
    }) {
      final r = (privateOff ? open : store).queryBytesWithMore(
        [
          Filter({
            'authors': authors,
            if (kinds != null) 'kinds': kinds,
            'limit': limit,
            if (since != null) 'since': since,
            if (until != null) 'until': until,
          }),
        ],
        authenticated: authenticated,
        hideGroups: hideGroups,
      );
      expect(
        [for (final e in r.events) e.id],
        expectedIds(
          authors,
          kinds,
          limit,
          since: since,
          until: until,
          dmVisible: dmVisible,
        ),
      );
      final total = expectedIds(
        authors,
        kinds,
        100000,
        since: since,
        until: until,
        dmVisible: dmVisible,
      ).length;
      expect(r.hasMore, total > limit);
    }

    // Dense several-kinds walk and bounds; the 9735s
    // and the DM at the top are stepped over.
    check(wanted, [1, 6, 7], 100);
    check(wanted, [1, 6, 7], 500);
    check(wanted, [6, 7], 50);
    check(wanted, [1, 6, 7], 50, since: 1700000100, until: 1700000150);
    check(wanted, [1, 6, 7], 50, until: 1700000010);
    // Sparse and absent decline to picked, same rows.
    check(
      [
        ...wanted.sublist(0, 5),
        for (var i = 0; i < 65; i++) hexOf('multi-sparse$i'),
      ],
      [1, 6, 7],
      50,
    );
    check(
      [for (var i = 0; i < 100; i++) hexOf('multi-absent$i')],
      [1, 6, 7],
      50,
    );
    // A private kind in the list never walks: anonymous
    // hides the DM, its recipient gets it.
    check(wanted, [1, 4], 50);
    check(wanted, [1, 4], 50, authenticated: {wanted[1]}, dmVisible: true);
    // Hidden groups named: the walk declines, same rows.
    check(wanted, [1, 6, 7], 50, hideGroups: {hexOf('multi-group')});
    // No kinds: private on keeps the gate (DM hidden,
    // picked); private off walks and serves everything
    // the filter admits, DM included.
    check(wanted, null, 100);
    check(wanted, null, 100, privateOff: true, dmVisible: true);
    check(wanted, null, 500, privateOff: true, dmVisible: true);
    check(
      wanted,
      null,
      50,
      since: 1700000100,
      until: 1700000150,
      privateOff: true,
      dmVisible: true,
    );
  });

  // Density collapse on the several-kinds walk: newest
  // are wanted (probe passes), then a long other-author
  // stretch passes the cap before the cut fills, so the
  // picked path redoes the reply exactly.
  test('present authors multi-kind walk cap redo: exact', () async {
    final dir = await Directory.systemTemp.createTemp('author_walk_mcap');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);

    final wanted = [for (var i = 0; i < 100; i++) hexOf('mcap-a$i')];
    final seeded = <Event>[];
    void save(Event e) {
      seeded.add(e);
      store.save(e);
    }

    const cycle = [1, 6, 7];
    for (var i = 0; i < 300; i++) {
      save(ev('mcap-old-$i', 'mcap-a${i % 100}', cycle[i % 3], 1700000000 + i));
    }
    for (var i = 0; i < 600; i++) {
      save(
        ev(
          'mcap-other-$i',
          'mcap-other-${i % 9}',
          cycle[i % 3],
          1700001000 + i,
        ),
      );
    }
    for (var i = 0; i < 40; i++) {
      save(ev('mcap-new-$i', 'mcap-a${i % 100}', cycle[i % 3], 1700002000 + i));
    }
    final all =
        seeded
            .where((e) => wanted.contains(e.pubkey) && cycle.contains(e.kind))
            .toList()
          ..sort((a, b) {
            final c = b.createdAt.compareTo(a.createdAt);
            return c != 0 ? c : a.id.compareTo(b.id);
          });
    final r = store.queryBytesWithMore([
      Filter({
        'authors': wanted,
        'kinds': [1, 6, 7],
        'limit': 50,
      }),
    ]);
    expect(
      [for (final e in r.events) e.id],
      [for (final e in all.take(50)) e.id],
    );
    expect(r.hasMore, isTrue);
  });
}
