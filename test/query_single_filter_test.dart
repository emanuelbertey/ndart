/// Single-filter fast path in _queryWithMore: with one
/// filter and no search the dedup set and the final sort
/// are skipped because every SQL path already returns each
/// event once, ordered by created_at descending, id
/// ascending. These cases pin that guarantee where a
/// duplicate could sneak in: an event carrying two values
/// of the driving tag letter, two tag letters at once,
/// several kinds (kind branches) and the hasMore hint
/// from the extra row; several filters still deduplicate.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('one filter: unique, ordered, hasMore; many filters dedupe', () async {
    final dir = await Directory.systemTemp.createTemp('single_filter');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final author = hexOf('author-single');
    Event ev(int i, int kind, List<List<String>> tags) => Event(
          id: hexOf('single-$i'),
          pubkey: author,
          createdAt: 1700000000 + i,
          kind: kind,
          tags: tags,
          content: 'event $i',
          sig: hexOf('sig-single-$i') + hexOf('sig2-single-$i'),
        );
    final events = [
      // Carries both values of the driving letter.
      ev(0, 1, [
        ['t', 'alpha'],
        ['t', 'beta'],
        ['p', author],
      ]),
      ev(1, 1, [
        ['t', 'alpha'],
        ['p', author],
      ]),
      ev(2, 7, [
        ['t', 'beta'],
      ]),
      ev(3, 7, [
        ['t', 'alpha'],
        ['t', 'beta'],
        ['p', author],
      ]),
      ev(4, 1, [
        ['t', 'gamma'],
      ]),
    ];
    for (final e in events) {
      expect(store.save(e), isTrue);
    }
    List<String> idsOf(List<Filter> filters) =>
        store.queryIdsWithMore(filters).ids;

    // Multi-value driving letter: events 3, 2, 1, 0 once each.
    expect(
        idsOf([
          Filter({
            '#t': ['alpha', 'beta'],
            'limit': 100
          })
        ]),
        [events[3].id, events[2].id, events[1].id, events[0].id]);
    // Two letters: driver plus probed letter, still once each.
    expect(
        idsOf([
          Filter({
            '#t': ['alpha', 'beta'],
            '#p': [author],
            'limit': 100
          })
        ]),
        [events[3].id, events[1].id, events[0].id]);
    // Kind branches.
    expect(
        idsOf([
          Filter({
            'kinds': [1, 7],
            'limit': 100
          })
        ]),
        [for (final e in events.reversed) e.id]);
    // hasMore from the extra row, and its absence.
    final cut = store.queryIdsWithMore([
      Filter({'limit': 2})
    ]);
    expect(cut.ids, [events[4].id, events[3].id]);
    expect(cut.hasMore, isTrue);
    final whole = store.queryIdsWithMore([
      Filter({'limit': 100})
    ]);
    expect(whole.hasMore, isFalse);
    // limit 0: nothing served, hint unknown.
    final zero = store.queryIdsWithMore([
      Filter({'limit': 0})
    ]);
    expect(zero.ids, isEmpty);
    expect(zero.hasMore, isNull);
    // Several filters still deduplicate and merge in order.
    expect(
        idsOf([
          Filter({
            '#t': ['alpha'],
            'limit': 100
          }),
          Filter({
            '#t': ['beta'],
            'limit': 100
          }),
        ]),
        [events[3].id, events[2].id, events[1].id, events[0].id]);
    // Bytes path agrees with ids on the single-filter path.
    final bytes = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        'limit': 100
      })
    ]);
    expect([for (final e in bytes.events) e.id],
        [events[3].id, events[2].id, events[1].id, events[0].id]);
    expect(bytes.hasMore, isFalse);
  });

  // Branch wrappers pick ids first and read the payload by
  // primary key for the survivors (sqlite_queries.dart):
  // the bytes, order, hasMore cut across branches, private
  // gate inside the branches and tracked expiration must
  // come back exactly as the payload-carrying wrapper did.
  test('branch wrappers: bytes, cut, gate, expiration', () async {
    final dir = await Directory.systemTemp.createTemp('branch_picked');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final author = hexOf('author-branch');
    final other = hexOf('other-branch');
    Event ev(int i, int kind, List<List<String>> tags) => Event(
          id: hexOf('branch-$i'),
          pubkey: author,
          createdAt: 1700000000 + i,
          kind: kind,
          tags: tags,
          content: 'branch event $i',
          sig: hexOf('sig-branch-$i') + hexOf('sig2-branch-$i'),
        );
    final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    final events = [
      ev(0, 1, [
        ['t', 'alpha'],
        ['t', 'beta'],
      ]),
      ev(1, 6, [
        ['t', 'beta'],
      ]),
      ev(2, 7, [
        ['t', 'alpha'],
        ['expiration', '$expires'],
      ]),
      // Private DM to the author: only the authenticated
      // author branch may pick it.
      ev(3, 4, [
        ['p', author],
      ]),
      ev(4, 1, [
        ['t', 'alpha'],
      ]),
    ];
    for (final e in events) {
      expect(store.save(e), isTrue);
    }

    // Kind branches, cut inside the merged order: the
    // extra row behind hasMore is the next branch row.
    final cut = store.queryBytesWithMore([
      Filter({
        'kinds': [1, 6, 7],
        'limit': 2
      })
    ]);
    expect([for (final e in cut.events) e.id], [events[4].id, events[2].id]);
    expect(cut.hasMore, isTrue);
    for (final e in cut.events) {
      final decoded = jsonDecode(utf8.decode(e.bytes)) as Map;
      expect(decoded['id'], e.id);
      expect(
          decoded['content'], events.firstWhere((x) => x.id == e.id).content);
    }
    // Whole reply through queryWithMore (event columns,
    // read by name) agrees, order included.
    final whole = store.queryWithMore([
      Filter({
        'kinds': [1, 6, 7],
        'limit': 100
      })
    ]);
    expect([for (final e in whole.events) e.id],
        [events[4].id, events[2].id, events[1].id, events[0].id]);
    expect(whole.hasMore, isFalse);
    // Tracked expiration survives the picked join.
    final cold = store.queryBytesCold([
      Filter({
        'kinds': [1, 6, 7],
        'limit': 100
      })
    ]);
    expect(cold.minExpiration, expires);
    // Tag branches: the event with both values once.
    final tagged = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        'limit': 100
      })
    ]);
    expect([for (final e in tagged.events) e.id],
        [events[4].id, events[2].id, events[1].id, events[0].id]);
    // Private gate inside kind branches: anonymous and a
    // third party never pick the DM; the author does.
    for (final auth in [
      <String>{},
      {other}
    ]) {
      final gated = store.queryBytesWithMore([
        Filter({
          'kinds': [1, 4],
          'limit': 100
        })
      ], authenticated: auth);
      expect(
          [for (final e in gated.events) e.id], [events[4].id, events[0].id]);
    }
    final own = store.queryBytesWithMore([
      Filter({
        'kinds': [1, 4],
        'limit': 100
      })
    ], authenticated: {
      author
    });
    expect([for (final e in own.events) e.id],
        [events[4].id, events[3].id, events[0].id]);
  });

  // Branch merge (sqlite_queries.dart): kind and tag
  // branches merge lazily in Dart from cursors instead of
  // the picked SQL wrapper. Dense interleaved branches,
  // created_at ties broken by id, a tag duplicate sitting
  // on the cut and the over-cap picked fallback must all
  // answer exactly as the wrapper did.
  test('branch merge: dense interleave, ties, dedup cut, fallback', () async {
    final dir = await Directory.systemTemp.createTemp('branch_merge');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final author = hexOf('author-merge');
    Event ev(String name, int kind, int createdAt, List<List<String>> tags) =>
        Event(
          id: hexOf('merge-$name'),
          pubkey: author,
          createdAt: createdAt,
          kind: kind,
          tags: tags,
          content: 'merge $name',
          sig: hexOf('sig-merge-$name') + hexOf('sig2-merge-$name'),
        );
    // Kinds 1/6/7 interleaved by date, with a three-way
    // tie at the top; every event carries both tag values
    // so the tag branches duplicate each row.
    final both = [
      ['t', 'alpha'],
      ['t', 'beta'],
    ];
    final events = [
      ev('a', 1, 1700000100, [
        ...both,
        ['t', 'gamma']
      ]),
      ev('b', 6, 1700000100, both),
      ev('c', 7, 1700000100, both),
      ev('d', 6, 1700000090, [
        ...both,
        ['t', 'gamma']
      ]),
      ev('e', 7, 1700000080, both),
      ev('f', 1, 1700000070, both),
      ev('g', 7, 1700000060, both),
    ];
    for (final e in events) {
      expect(store.save(e), isTrue);
    }
    final expected = [...events]..sort((x, y) {
        final c = y.createdAt.compareTo(x.createdAt);
        return c != 0 ? c : x.id.compareTo(y.id);
      });
    final expectedIds = [for (final e in expected) e.id];

    // Dense kind merge, whole and cut inside the tie.
    final whole = store.queryBytesWithMore([
      Filter({
        'kinds': [1, 6, 7],
        'limit': 100
      })
    ]);
    expect([for (final e in whole.events) e.id], expectedIds);
    expect(whole.hasMore, isFalse);
    final cut = store.queryBytesWithMore([
      Filter({
        'kinds': [1, 6, 7],
        'limit': 2
      })
    ]);
    expect([for (final e in cut.events) e.id], expectedIds.sublist(0, 2));
    expect(cut.hasMore, isTrue);
    // The event-columns path merges the same way.
    final wholeEvents = store.queryWithMore([
      Filter({
        'kinds': [1, 6, 7],
        'limit': 100
      })
    ]);
    expect([for (final e in wholeEvents.events) e.id], expectedIds);

    // Tag merge: duplicates never count toward the cut,
    // so limit 6 still proves a seventh unique event.
    final tagged = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        'limit': 100
      })
    ]);
    expect([for (final e in tagged.events) e.id], expectedIds);
    expect(tagged.hasMore, isFalse);
    final taggedCut = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        'limit': 6
      })
    ]);
    expect([for (final e in taggedCut.events) e.id], expectedIds.sublist(0, 6));
    expect(taggedCut.hasMore, isTrue);
    // Three values, some events carrying all three: the
    // copies share merge date and id, land adjacent in
    // the merged order and dedup against the last merged
    // id alone, ties included.
    final triple = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta', 'gamma'],
        'limit': 6
      })
    ]);
    expect([for (final e in triple.events) e.id], expectedIds.sublist(0, 6));
    expect(triple.hasMore, isTrue);

    // Over the merge cap (17 kinds) the picked wrapper
    // answers the same rows in the same order.
    final wide = store.queryBytesWithMore([
      Filter({
        'kinds': [1, 6, 7, for (var k = 100; k < 114; k++) k],
        'limit': 100
      })
    ]);
    expect([for (final e in wide.events) e.id], expectedIds);
    expect(wide.hasMore, isFalse);
  });

  // Overlapping tag values (sqlite_queries.dart): when a
  // peek of the second value's newest events shows many
  // also carry the first, later branches exclude events
  // carrying an earlier value instead of stepping their
  // duplicate heads, walking a capped candidate list; if
  // the cap could hide a row behind the merged tail the
  // plain merge redoes the reply. Every shape below must
  // answer exactly the brute-force order.
  test('tag overlap exclusion: cut, cap redo, gate, expiration', () async {
    final dir = await Directory.systemTemp.createTemp('tag_overlap');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final author = hexOf('author-overlap');
    final other = hexOf('other-overlap');
    var n = 0;
    Event ev(int kind, int createdAt, List<List<String>> tags,
            {String? pubkey}) =>
        Event(
          id: hexOf('overlap-${n++}'),
          pubkey: pubkey ?? author,
          createdAt: createdAt,
          kind: kind,
          tags: tags,
          content: 'overlap event',
          sig: hexOf('sig-overlap-$n') + hexOf('sig2-overlap-$n'),
        );
    final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    final events = <Event>[
      // Newest beta events also carry alpha, so the peek
      // picks the excluding branches; they are kind 7, so
      // a kinds[1] reply walks past all of them -- more
      // than the candidate cap at limit 10 -- before the
      // beta-only kind-1 events, which are newer than
      // every alpha kind-1 event: the cap hides them
      // behind the merged tail and the plain merge must
      // redo the reply.
      for (var i = 0; i < 30; i++)
        ev(7, 1700001000 - i, [
          ['t', 'alpha'],
          ['t', 'beta'],
        ]),
      for (var i = 0; i < 15; i++)
        ev(1, 1700000900 - i, [
          ['t', 'beta'],
          if (i == 0) ['expiration', '$expires'],
        ]),
      for (var i = 0; i < 15; i++)
        ev(1, 1700000800 - i, [
          ['t', 'alpha'],
          ['t', 'gamma'],
        ]),
      // Half-overlap dense band: even events carry both
      // values, odd ones beta alone, ties included.
      for (var i = 0; i < 40; i++)
        ev(
            1,
            1700000700 - (i ~/ 2),
            [
              if (i.isEven) ['t', 'alpha'],
              ['t', 'beta'],
              ['t', 'gamma'],
            ],
            pubkey: i % 3 == 0 ? other : author),
      // Private DM carrying both values: gated inside
      // the excluding branch too.
      ev(4, 1700000600, [
        ['t', 'alpha'],
        ['t', 'beta'],
        ['p', author],
      ]),
    ];
    for (final e in events) {
      expect(store.save(e), isTrue);
    }
    List<String> brute(bool Function(Event) keep, int limit) {
      final kept = events.where(keep).toList()
        ..sort((x, y) {
          final c = y.createdAt.compareTo(x.createdAt);
          return c != 0 ? c : x.id.compareTo(y.id);
        });
      return [for (final e in kept.take(limit)) e.id];
    }

    bool hasTag(Event e, String v) =>
        e.tags.any((t) => t.length > 1 && t[0] == 't' && t[1] == v);
    // Cap redo: beta-only kind-1 events ahead of alpha's.
    final redo = store.queryBytesWithMore([
      Filter({
        'kinds': [1],
        '#t': ['alpha', 'beta'],
        'limit': 10
      })
    ]);
    expect(
        [for (final e in redo.events) e.id],
        brute((e) => e.kind == 1 && (hasTag(e, 'alpha') || hasTag(e, 'beta')),
            10));
    expect(redo.hasMore, isTrue);
    // Tracked expiration from an excluding-branch winner.
    final cold = store.queryBytesCold([
      Filter({
        'kinds': [1],
        '#t': ['alpha', 'beta'],
        'limit': 10
      })
    ], knownGeneration: (
      0,
      0
    ));
    expect(cold.minExpiration, expires);
    // Dense half-overlap, cut inside the band, three
    // values, and authors plus tags.
    for (final limit in [5, 25, 100]) {
      final r = store.queryBytesWithMore([
        Filter({
          'kinds': [1],
          '#t': ['alpha', 'beta'],
          'limit': limit,
          'until': 1700000700,
        })
      ]);
      expect(
          [for (final e in r.events) e.id],
          brute(
              (e) =>
                  e.kind == 1 &&
                  e.createdAt <= 1700000700 &&
                  (hasTag(e, 'alpha') || hasTag(e, 'beta')),
              limit));
    }
    final triple = store.queryBytesWithMore([
      Filter({
        'kinds': [1],
        '#t': ['alpha', 'beta', 'gamma'],
        'limit': 30,
        'until': 1700000700,
      })
    ]);
    expect(
        [for (final e in triple.events) e.id],
        brute(
            (e) =>
                e.kind == 1 &&
                e.createdAt <= 1700000700 &&
                (hasTag(e, 'alpha') || hasTag(e, 'beta') || hasTag(e, 'gamma')),
            30));
    final authored = store.queryBytesWithMore([
      Filter({
        'kinds': [1],
        'authors': [author],
        '#t': ['alpha', 'beta'],
        'limit': 30,
        'until': 1700000700,
      })
    ]);
    expect(
        [for (final e in authored.events) e.id],
        brute(
            (e) =>
                e.kind == 1 &&
                e.pubkey == author &&
                e.createdAt <= 1700000700 &&
                (hasTag(e, 'alpha') || hasTag(e, 'beta')),
            30));
    // The DM stays gated for anonymous and third parties,
    // and reaches its author through the same branches.
    for (final auth in [
      <String>{},
      {other}
    ]) {
      final gated = store.queryBytesWithMore([
        Filter({
          '#t': ['alpha', 'beta'],
          'limit': 100,
          'until': 1700000600,
        })
      ], authenticated: auth);
      expect([for (final e in gated.events) e.id], isEmpty);
    }
    final own = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        'limit': 100,
        'until': 1700000600,
      })
    ], authenticated: {
      author
    });
    expect([for (final e in own.events) e.id], [events.last.id]);
  });

  // The same exclusion with another letter beside the
  // driver (`#t[alpha, beta] + #p[person]`, and a
  // multi-value `#e` probed by EXISTS): the other
  // letter probes the capped candidate walk, so the
  // duplicate heads pay neither its probe nor the
  // payload. Filler events carrying only the other
  // letters make the t letter the rarest, so it drives.
  test('tag overlap exclusion with another letter', () async {
    final dir = await Directory.systemTemp.createTemp('tag_overlap2');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final author = hexOf('author-overlap2');
    final person = hexOf('person-overlap2');
    final ref1 = hexOf('ref1-overlap2');
    final ref2 = hexOf('ref2-overlap2');
    var n = 0;
    Event ev(int kind, int createdAt, List<List<String>> tags) => Event(
          id: hexOf('overlap2-${n++}'),
          pubkey: author,
          createdAt: createdAt,
          kind: kind,
          tags: tags,
          content: 'overlap event',
          sig: hexOf('sig-overlap2-$n') + hexOf('sig2-overlap2-$n'),
        );
    final events = <Event>[
      // Cap redo shape, as in the single-letter test:
      // newest beta events carry alpha too and are
      // kind 7, beta-only kind-1 events behind them are
      // newer than every alpha kind-1 event.
      for (var i = 0; i < 30; i++)
        ev(7, 1700001000 - i, [
          ['t', 'alpha'],
          ['t', 'beta'],
          ['p', person],
          ['e', ref1],
          ['e', ref2],
        ]),
      for (var i = 0; i < 15; i++)
        ev(1, 1700000900 - i, [
          ['t', 'beta'],
          ['p', person],
          ['e', ref1],
        ]),
      for (var i = 0; i < 15; i++)
        ev(1, 1700000800 - i, [
          ['t', 'alpha'],
          ['p', person],
          ['e', ref2],
        ]),
      // Dense half-overlap band; odd events carry
      // neither e value, so the EXISTS probe filters.
      for (var i = 0; i < 40; i++)
        ev(1, 1700000700 - (i ~/ 2), [
          if (i.isEven) ['t', 'alpha'],
          ['t', 'beta'],
          ['p', person],
          if (i.isEven) ['e', i % 4 == 0 ? ref1 : ref2],
        ]),
      // Private DM to person carrying both values.
      ev(4, 1700000600, [
        ['t', 'alpha'],
        ['t', 'beta'],
        ['p', person],
      ]),
      // Filler: only the other letters, so t drives.
      for (var i = 0; i < 200; i++)
        ev(1, 1700000500 - i, [
          ['t', 'other'],
          ['p', person],
          ['e', ref1],
          ['e', ref2],
        ]),
    ];
    for (final e in events) {
      expect(store.save(e), isTrue);
    }
    List<String> brute(bool Function(Event) keep, int limit) {
      final kept = events.where(keep).toList()
        ..sort((x, y) {
          final c = y.createdAt.compareTo(x.createdAt);
          return c != 0 ? c : x.id.compareTo(y.id);
        });
      return [for (final e in kept.take(limit)) e.id];
    }

    bool has(Event e, String name, String v) =>
        e.tags.any((t) => t.length > 1 && t[0] == name && t[1] == v);
    bool tAB(Event e) => has(e, 't', 'alpha') || has(e, 't', 'beta');
    // Cap redo with the p probe inside the branch.
    final redo = store.queryBytesWithMore([
      Filter({
        'kinds': [1],
        '#t': ['alpha', 'beta'],
        '#p': [person],
        'limit': 10
      })
    ]);
    expect([for (final e in redo.events) e.id],
        brute((e) => e.kind == 1 && tAB(e) && has(e, 'p', person), 10));
    expect(redo.hasMore, isTrue);
    // Dense band cut, single-value other letter.
    for (final limit in [5, 25, 100]) {
      final r = store.queryBytesWithMore([
        Filter({
          'kinds': [1],
          '#t': ['alpha', 'beta'],
          '#p': [person],
          'limit': limit,
          'until': 1700000700,
        })
      ]);
      expect(
          [for (final e in r.events) e.id],
          brute(
              (e) =>
                  e.kind == 1 &&
                  e.createdAt <= 1700000700 &&
                  tAB(e) &&
                  has(e, 'p', person),
              limit));
    }
    // Multi-value other letter (EXISTS probe).
    final byE = store.queryBytesWithMore([
      Filter({
        'kinds': [1],
        '#t': ['alpha', 'beta'],
        '#e': [ref1, ref2],
        'limit': 25,
        'until': 1700000700,
      })
    ]);
    expect(
        [for (final e in byE.events) e.id],
        brute(
            (e) =>
                e.kind == 1 &&
                e.createdAt <= 1700000700 &&
                tAB(e) &&
                (has(e, 'e', ref1) || has(e, 'e', ref2)),
            25));
    // The DM stays gated for anonymous and reaches its
    // recipient through the excluding branches.
    final gated = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        '#p': [person],
        'limit': 100,
        'until': 1700000600,
      })
    ]);
    expect([for (final e in gated.events) e.id], isEmpty);
    final own = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        '#p': [person],
        'limit': 100,
        'until': 1700000600,
      })
    ], authenticated: {
      person
    });
    expect([for (final e in own.events) e.id],
        brute((e) => e.createdAt <= 1700000600 && tAB(e), 100));
  });
}
