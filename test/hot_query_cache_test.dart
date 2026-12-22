/// The hot REQ result cache (queryBytesWithMore) must serve
/// byte-identical replies while nothing is written, and
/// never a stale one: any insert, deletion or replacement
/// invalidates it (database generation), a private or
/// group-gated reply is only served to the same gate set
/// that produced it, and a reply whose events (or the extra
/// row behind the `more` hint) expire is dropped once the
/// clock passes their earliest expiration.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(
  String name, {
  String? author,
  int kind = 1,
  int createdAt = 1700000000,
  List<List<String>> tags = const [],
}) => Event(
  id: hexOf(name),
  pubkey: author ?? hexOf('author-hot'),
  createdAt: createdAt,
  kind: kind,
  tags: tags,
  content: 'content $name',
  sig: hexOf('sig-$name') + hexOf('sig2-$name'),
);

void main() {
  test('hot cache: identical repeat, invalidated by every write', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final filter = Filter({
      'kinds': [1],
      'limit': 10,
    });

    store.save(ev('one', createdAt: 1700000001));
    store.save(ev('two', createdAt: 1700000002));
    final first = store.queryBytesWithMore([filter]);
    final repeat = store.queryBytesWithMore([filter]);
    expect(
      [for (final e in repeat.events) e.id],
      [for (final e in first.events) e.id],
    );
    expect(repeat.hasMore, first.hasMore);
    expect(
      [for (final e in repeat.events) utf8.decode(e.bytes)],
      [for (final e in first.events) utf8.decode(e.bytes)],
    );

    // Insert: the next identical query must see the new
    // event, not the cached reply.
    store.save(ev('three', createdAt: 1700000003));
    final afterInsert = store.queryBytesWithMore([filter]);
    expect(afterInsert.events.first.id, hexOf('three'));
    expect(afterInsert.events, hasLength(3));

    // Deletion (NIP-09 kind 5 by the author): gone from the
    // next identical query.
    expect(
      store.applyDeletion(
        ev(
          'delete-three',
          kind: 5,
          createdAt: 1700000004,
          tags: [
            ['e', hexOf('three')],
          ],
        ),
      ),
      isNull,
    );
    final afterDelete = store.queryBytesWithMore([filter]);
    expect([
      for (final e in afterDelete.events) e.id,
    ], isNot(contains(hexOf('three'))));

    // Replacement (kind 0): the newer profile replaces the
    // cached one.
    final profile = Filter({
      'kinds': [0],
      'limit': 10,
    });
    store.save(ev('profile-old', kind: 0, createdAt: 1700000010));
    expect(
      store.queryBytesWithMore([profile]).events.single.id,
      hexOf('profile-old'),
    );
    store.save(ev('profile-new', kind: 0, createdAt: 1700000011));
    expect(
      store.queryBytesWithMore([profile]).events.single.id,
      hexOf('profile-new'),
    );
  });

  test('hot cache: private and group replies never cross gates', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache_gates');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final recipient = hexOf('recipient-hot');
    store.save(
      ev(
        'wrap-hot',
        kind: 1059,
        createdAt: 1700000100,
        tags: [
          ['p', recipient],
        ],
      ),
    );
    final wraps = Filter({
      'kinds': [1059],
      'limit': 10,
    });
    // Authenticated first (caches the wrap), anonymous after
    // must not receive it from the cache.
    expect(
      store.queryBytesWithMore([wraps], authenticated: {recipient}).events,
      hasLength(1),
    );
    expect(store.queryBytesWithMore([wraps]).events, isEmpty);
    expect(
      store
          .queryBytesWithMore([wraps], authenticated: {hexOf('someone-else')})
          .events,
      isEmpty,
    );
    // And the recipient still gets it (its own entry).
    expect(
      store.queryBytesWithMore([wraps], authenticated: {recipient}).events,
      hasLength(1),
    );

    // Hidden NIP-29 group: visible with no hidden set,
    // hidden with the group in the set, in both orders.
    store.save(
      ev(
        'group-msg',
        kind: 9,
        createdAt: 1700000200,
        tags: [
          ['h', 'group-hot'],
        ],
      ),
    );
    final group = Filter({
      'kinds': [9],
      'limit': 10,
    });
    expect(store.queryBytesWithMore([group]).events, hasLength(1));
    expect(
      store.queryBytesWithMore([group], hideGroups: {'group-hot'}).events,
      isEmpty,
    );
    expect(store.queryBytesWithMore([group]).events, hasLength(1));
  });

  test(
    'hot cache: multi-id hidden sets key by content, not identity',
    () async {
      final dir = await Directory.systemTemp.createTemp('hot_cache_tokens');
      addTearDown(() => dir.delete(recursive: true));
      final store = SqliteStore.open('${dir.path}/relay.db');
      addTearDown(store.close);
      store.save(
        ev(
          'group-msg-2',
          kind: 9,
          createdAt: 1700000200,
          tags: [
            ['h', 'group-a'],
          ],
        ),
      );
      final group = Filter({
        'kinds': [9],
        'limit': 10,
      });
      // Hiding other groups keeps the message; the reply is
      // admitted on the second sight and an equal set in a
      // different object (built in the other order) hits the
      // very same cached list, through the gate token.
      final hiding = {'group-b', 'group-c'};
      expect(
        store.queryBytesWithMore([group], hideGroups: hiding).events,
        hasLength(1),
      );
      store.queryBytesWithMore([group], hideGroups: hiding);
      final hit = store
          .queryBytesWithMore([group], hideGroups: {'group-c', 'group-b'})
          .events;
      final hitAgain = store.queryBytesWithMore([
        group,
      ], hideGroups: hiding).events;
      expect(identical(hit, hitAgain), isTrue);
      // A set that also hides the message's group is a
      // different gate and never receives that entry.
      expect(
        store
            .queryBytesWithMore(
              [group],
              hideGroups: {'group-a', 'group-b', 'group-c'},
            )
            .events,
        isEmpty,
      );
      expect(
        store
            .queryBytesWithMore([group], hideGroups: {'group-c', 'group-b'})
            .events,
        hasLength(1),
      );
      // The count cache keys the same way.
      expect(store.count([group], hideGroups: hiding), 1);
      expect(store.count([group], hideGroups: {'group-c', 'group-b'}), 1);
      expect(store.count([group], hideGroups: {'group-a', 'group-b'}), 0);
      expect(store.count([group], hideGroups: hiding), 1);
    },
  );

  test('hot cache: reply dropped once its events expire', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache_exp');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Newest expires in 1 s; the one behind it is the extra
    // row for limit 1... both orders matter: with limit 1
    // the served event expires, with limit 2 both are
    // served. A second pair checks the extra row alone:
    // served event never expires, extra expires in 1 s, so
    // hasMore must flip to false after the clock passes.
    store.save(
      ev(
        'expiring',
        createdAt: now,
        tags: [
          ['expiration', '${now + 1}'],
        ],
      ),
    );
    store.save(ev('stable', createdAt: now - 10));
    final one = Filter({
      'kinds': [1],
      'limit': 1,
    });
    // Extra-row-only expiry (kind 7): the served event
    // never expires, the row behind hasMore does.
    store.save(
      ev(
        'extra-expiring',
        kind: 7,
        createdAt: now - 20,
        tags: [
          ['expiration', '${now + 1}'],
        ],
      ),
    );
    store.save(ev('extra-stable', kind: 7, createdAt: now - 10));
    final seven = Filter({
      'kinds': [7],
      'limit': 1,
    });
    final sevenBefore = store.queryBytesWithMore([seven]);
    expect(sevenBefore.events.single.id, hexOf('extra-stable'));
    expect(sevenBefore.hasMore, isTrue);
    final before = store.queryBytesWithMore([one]);
    expect(before.events.single.id, hexOf('expiring'));
    expect(before.hasMore, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 2300));
    final after = store.queryBytesWithMore([one]);
    expect(after.events.single.id, hexOf('stable'));
    expect(after.hasMore, isFalse);
    final sevenAfter = store.queryBytesWithMore([seven]);
    expect(sevenAfter.events.single.id, hexOf('extra-stable'));
    expect(sevenAfter.hasMore, isFalse);
  });

  test('hot cache: crafted filter values never share a key, '
      'and a write from another connection invalidates', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache_key');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    final store = SqliteStore.open(path);
    addTearDown(store.close);

    // Tag values carrying the key's own separators and
    // length prefixes: '#t [a, b]' and '#t [a1:b]' are
    // different queries and must not serve each other's
    // cached reply.
    store.save(
      ev(
        'tagged-a',
        createdAt: 1700000001,
        tags: [
          ['t', 'a'],
        ],
      ),
    );
    store.save(
      ev(
        'tagged-crafted',
        createdAt: 1700000002,
        tags: [
          ['t', 'a1:b'],
        ],
      ),
    );
    final twoValues = Filter({
      '#t': ['a', 'b'],
      'limit': 10,
    });
    final crafted = Filter({
      '#t': ['a1:b'],
      'limit': 10,
    });
    expect(
      [
        for (final e in store.queryBytesWithMore([twoValues]).events) e.id,
      ],
      [hexOf('tagged-a')],
    );
    expect(
      [
        for (final e in store.queryBytesWithMore([crafted]).events) e.id,
      ],
      [hexOf('tagged-crafted')],
    );
    // And back: the first reply is still its own.
    expect(
      [
        for (final e in store.queryBytesWithMore([twoValues]).events) e.id,
      ],
      [hexOf('tagged-a')],
    );

    // Adjacent integer fields: since/limit 1700000001/23
    // against 1700000012/3 must not merge into one key.
    final wide = Filter({
      'kinds': [1],
      'since': 1700000001,
      'limit': 23,
    });
    final narrow = Filter({
      'kinds': [1],
      'since': 1700000012,
      'limit': 3,
    });
    expect(store.queryBytesWithMore([wide]).events, hasLength(2));
    expect(store.queryBytesWithMore([narrow]).events, isEmpty);

    // A write through a second connection to the same file
    // changes data_version: the cached reply must not
    // outlive it.
    final other = SqliteStore.open(path);
    other.save(ev('from-other-connection', createdAt: 1700000003));
    other.close();
    final after = store.queryBytesWithMore([wide]);
    expect(after.events.first.id, hexOf('from-other-connection'));
    expect(after.events, hasLength(3));
  });

  test(
    'hot cache: reply stored under an old generation is never served',
    () async {
      final dir = await Directory.systemTemp.createTemp('hot_cache_stale');
      addTearDown(() => dir.delete(recursive: true));
      final store = SqliteStore.open('${dir.path}/relay.db');
      addTearDown(store.close);
      final filter = Filter({
        'kinds': [1],
        'limit': 10,
      });
      store.save(ev('before', createdAt: 1700000001));
      // Lookup and cold reply, then a write lands before the
      // reply is offered to the cache under the lookup's
      // generation (the synchronous path no longer re-reads
      // the generation at store time): the entry is dead on
      // arrival, because both generation counters only move
      // forward, and the next query must compute fresh.
      final lookup = store.queryBytesCacheLookup([filter]);
      expect(lookup.hit, isNull);
      final cold = store.queryBytesCold([
        filter,
      ], knownGeneration: lookup.generation);
      store.save(ev('after', createdAt: 1700000002));
      store.queryBytesCacheStore(
        lookup.key,
        lookup.generation,
        cold.events,
        cold.hasMore,
        cold.minExpiration,
      );
      final next = store.queryBytesWithMore([filter]);
      expect(next.events.first.id, hexOf('after'));
      expect(next.events, hasLength(2));
      // And the fresh reply is the one now cached.
      final repeat = store.queryBytesWithMore([filter]);
      expect(
        [for (final e in repeat.events) e.id],
        [for (final e in next.events) e.id],
      );
    },
  );

  test('hot cache admission: first sight is not retained, repeat is', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache_admit');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    store.save(ev('one', createdAt: 1700000001));
    final filter = Filter({
      'kinds': [1],
      'limit': 10,
    });
    final other = Filter({
      'kinds': [1],
      'limit': 5,
    });

    // First sight: computed and served, but not stored,
    // so the next lookup is still a miss. A different
    // query does not admit this one either.
    final first = store.queryBytesWithMore([filter]);
    expect(first.events, hasLength(1));
    expect(store.queryBytesCacheLookup([other]).admit, isFalse);
    final secondLookup = store.queryBytesCacheLookup([filter]);
    expect(secondLookup.hit, isNull);
    expect(secondLookup.admit, isTrue);

    // Second sight stores; the third is a hit with the
    // same bytes. A write then makes the entry stale,
    // and the stale entry still proves the query repeats,
    // so the fresh reply is admitted at once.
    final second = store.queryBytesWithMore([filter]);
    expect(
      [for (final e in second.events) e.id],
      [for (final e in first.events) e.id],
    );
    final hit = store.queryBytesCacheLookup([filter]);
    expect(hit.hit, isNotNull);
    expect(
      [for (final e in hit.hit!.events) e.id],
      [for (final e in first.events) e.id],
    );
    store.save(ev('two', createdAt: 1700000002));
    final stale = store.queryBytesCacheLookup([filter]);
    expect(stale.hit, isNull);
    expect(stale.admit, isTrue);
    final fresh = store.queryBytesWithMore([filter]);
    expect(fresh.events, hasLength(2));
    expect(store.queryBytesCacheLookup([filter]).hit, isNotNull);
  });

  test('cold bytes: slim columns and untracked expiration agree', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache_slim');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    store.save(
      ev(
        'plain',
        createdAt: 1700000001,
        tags: [
          ['t', 'a'],
          ['t', 'b'],
        ],
      ),
    );
    store.save(
      ev(
        'expiring',
        createdAt: 1700000002,
        tags: [
          ['expiration', '$expires'],
          ['t', 'a'],
        ],
      ),
    );
    store.save(ev('other-kind', kind: 2, createdAt: 1700000003));

    // Slim shape (one kind, no tags): tracking the
    // expiration reports it, skipping it reports null,
    // and the reply is byte-identical either way.
    final slim = Filter({
      'kinds': [1],
      'limit': 10,
    });
    final tracked = store.queryBytesCold([slim]);
    final untracked = store.queryBytesCold([slim], trackExpiration: false);
    expect(tracked.minExpiration, expires);
    expect(untracked.minExpiration, isNull);
    expect(
      [for (final e in untracked.events) e.id],
      [for (final e in tracked.events) e.id],
    );
    expect(
      [for (final e in untracked.events) utf8.decode(e.bytes)],
      [for (final e in tracked.events) utf8.decode(e.bytes)],
    );
    expect(untracked.hasMore, tracked.hasMore);
    // The slim shape selects no id column: each id is
    // read out of the assembled bytes, and the extra
    // row behind hasMore the same way.
    expect(
      [for (final e in tracked.events) e.id],
      [hexOf('expiring'), hexOf('plain')],
    );
    final one = store.queryBytesCold([
      Filter({
        'kinds': [1],
        'limit': 1,
      }),
    ], trackExpiration: false);
    expect(one.events.single.id, hexOf('expiring'));
    expect(one.hasMore, isTrue);

    // Shapes whose UNION/GROUP BY wrappers order by
    // created_at in the outer query (several kinds,
    // several tag values) keep the full column list and
    // answer the same with and without tracking.
    for (final filter in [
      Filter({
        'kinds': [1, 2],
        'limit': 10,
      }),
      Filter({
        '#t': ['a', 'b'],
        'limit': 10,
      }),
    ]) {
      final full = store.queryBytesCold([filter]);
      final skipped = store.queryBytesCold([filter], trackExpiration: false);
      expect(full.minExpiration, expires);
      expect(skipped.minExpiration, isNull);
      expect(
        [for (final e in skipped.events) e.id],
        [for (final e in full.events) e.id],
      );
      expect(skipped.hasMore, full.hasMore);
    }

    // A single tag value walks event_tags flat, so it
    // takes the slim shape too: ids out of the bytes,
    // the extra row behind hasMore likewise, and the
    // expiration still tracked on request.
    store.save(
      ev(
        'tagged-kind2',
        kind: 2,
        createdAt: 1700000004,
        tags: [
          ['t', 'a'],
        ],
      ),
    );
    final tag = Filter({
      '#t': ['a'],
      'limit': 10,
    });
    final tagTracked = store.queryBytesCold([tag]);
    final tagUntracked = store.queryBytesCold([tag], trackExpiration: false);
    expect(
      [for (final e in tagTracked.events) e.id],
      [hexOf('tagged-kind2'), hexOf('expiring'), hexOf('plain')],
    );
    expect(tagTracked.minExpiration, expires);
    expect(tagUntracked.minExpiration, isNull);
    expect(
      [for (final e in tagUntracked.events) utf8.decode(e.bytes)],
      [for (final e in tagTracked.events) utf8.decode(e.bytes)],
    );
    expect(tagTracked.hasMore, isFalse);
    final tagOne = store.queryBytesCold([
      Filter({
        '#t': ['a'],
        'limit': 1,
      }),
    ], trackExpiration: false);
    expect(tagOne.events.single.id, hexOf('tagged-kind2'));
    expect(tagOne.hasMore, isTrue);

    // The same tag with a rare kind drives from events
    // instead (restRarerThanTag) and wraps in GROUP BY
    // id: that path keeps the full columns and answers
    // the same either way.
    final rareRest = Filter({
      'kinds': [2],
      '#t': ['a'],
      'limit': 10,
    });
    final rareTracked = store.queryBytesCold([rareRest]);
    final rareUntracked = store.queryBytesCold([
      rareRest,
    ], trackExpiration: false);
    expect([for (final e in rareTracked.events) e.id], [hexOf('tagged-kind2')]);
    expect(rareTracked.minExpiration, isNull);
    expect(
      [for (final e in rareUntracked.events) e.id],
      [for (final e in rareTracked.events) e.id],
    );
    expect(rareTracked.hasMore, isFalse);

    // One filter builds the reply records directly (no
    // date is read: the sort never runs), several
    // filters keep the dated tuples for the final sort
    // and dedup. Both answer the same ids in the same
    // order as queryWithMore, search included.
    final multi = [
      Filter({
        'kinds': [1],
        'limit': 10,
      }),
      Filter({
        'kinds': [2],
        'limit': 10,
      }),
      Filter({
        '#t': ['a'],
        'limit': 10,
      }),
    ];
    final multiCold = store.queryBytesCold(multi);
    expect(
      [for (final e in multiCold.events) e.id],
      [for (final e in store.queryWithMore(multi).events) e.id],
    );
    expect(multiCold.hasMore, store.queryWithMore(multi).hasMore);
    final search = Filter({'search': 'content', 'limit': 10});
    final searchCold = store.queryBytesCold([search]);
    expect(
      [for (final e in searchCold.events) e.id],
      [
        for (final e in store.queryWithMore([search]).events) e.id,
      ],
    );
    expect(searchCold.hasMore, isFalse);
  });

  test(
    'hot cache: hits share the stored list, cold list cannot poison it',
    () async {
      final dir = await Directory.systemTemp.createTemp('hot_cache_unmod');
      addTearDown(() => dir.delete(recursive: true));
      final store = SqliteStore.open('${dir.path}/relay.db');
      addTearDown(store.close);
      store.save(ev('one', createdAt: 1700000001));
      store.save(ev('two', createdAt: 1700000002));
      final filter = Filter({
        'kinds': [1],
        'limit': 10,
      });
      // First sight computes, second stores; mutating the
      // cold list handed to the caller must not reach the
      // stored copy.
      store.queryBytesWithMore([filter]);
      final cold = store.queryBytesWithMore([filter]);
      cold.events.clear();
      // The hit is the stored list itself, shared with
      // every later hit (the documented contract is: never
      // mutate a reply): same ids and bytes as a fresh
      // query, and the very same list object.
      final hit = store.queryBytesWithMore([filter]);
      expect([for (final e in hit.events) e.id], [hexOf('two'), hexOf('one')]);
      final again = store.queryBytesWithMore([filter]);
      expect(identical(again.events, hit.events), isTrue);
      expect(
        [for (final e in again.events) e.id],
        [hexOf('two'), hexOf('one')],
      );
      expect(
        [for (final e in again.events) utf8.decode(e.bytes)],
        [for (final e in hit.events) utf8.decode(e.bytes)],
      );
    },
  );

  test('generation: own write moves total_changes, foreign moves '
      'data_version, no snapshot left behind', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache_gen');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    final store = SqliteStore.open(path);
    addTearDown(store.close);

    final start = store.prepared.generation();
    expect(store.prepared.generation(), start);

    // A write on this connection moves total_changes; the
    // save right after a generation read also proves the
    // read left no read snapshot behind (its BEGIN
    // IMMEDIATE would fail with SQLITE_BUSY_SNAPSHOT).
    store.save(ev('own', createdAt: 1700000001));
    final afterOwn = store.prepared.generation();
    expect(afterOwn.$1, greaterThan(start.$1));
    expect(afterOwn.$2, start.$2);

    // A write through another connection moves
    // data_version and not this connection's total_changes.
    final other = SqliteStore.open(path);
    other.save(ev('foreign', createdAt: 1700000002));
    other.close();
    final afterForeign = store.prepared.generation();
    expect(afterForeign.$1, afterOwn.$1);
    expect(afterForeign.$2, greaterThan(afterOwn.$2));
  });

  test('hot cache: common single-filter shapes never share an entry', () async {
    final dir = await Directory.systemTemp.createTemp('hot_shapes');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final alice = hexOf('alice-shapes');
    final bob = hexOf('bob-shapes');
    store.save(
      ev(
        'a1',
        author: alice,
        createdAt: 1700000001,
        tags: [
          ['t', 'nostr'],
        ],
      ),
    );
    store.save(ev('a2', author: alice, createdAt: 1700000002));
    store.save(
      ev(
        'b1',
        author: bob,
        createdAt: 1700000003,
        tags: [
          ['t', 'other'],
        ],
      ),
    );
    store.save(ev('k2', author: bob, kind: 2, createdAt: 1700000004));

    // Each shape below takes (or nearly takes) the
    // interpolated-key fast path; interleaved repeats must
    // keep serving their own rows, never a neighbour's
    // cached reply.
    final cases = <(Map<String, dynamic>, List<String>)>[
      (
        {
          'kinds': [1],
          'limit': 1,
        },
        [hexOf('b1')],
      ),
      (
        {
          'kinds': [1],
          'limit': 2,
        },
        [hexOf('b1'), hexOf('a2')],
      ),
      (
        {
          'kinds': [2],
          'limit': 1,
        },
        [hexOf('k2')],
      ),
      ({'limit': 1}, [hexOf('k2')]),
      ({'kinds': <int>[], 'limit': 1}, []),
      (
        {
          'authors': [alice],
          'kinds': [1],
          'limit': 10,
        },
        [hexOf('a2'), hexOf('a1')],
      ),
      (
        {
          'authors': [bob],
          'kinds': [1],
          'limit': 10,
        },
        [hexOf('b1')],
      ),
      (
        {
          'kinds': [1],
          '#t': ['nostr'],
          'limit': 10,
        },
        [hexOf('a1')],
      ),
      (
        {
          'kinds': [1],
          '#t': ['other'],
          'limit': 10,
        },
        [hexOf('b1')],
      ),
    ];
    for (var round = 0; round < 3; round++) {
      for (final (raw, ids) in cases) {
        final r = store.queryBytesWithMore([Filter(raw)]);
        expect(
          [for (final e in r.events) e.id],
          ids,
          reason: 'round $round filter $raw',
        );
      }
      // Same fast shape under different gates.
      final anon = store.queryBytesWithMore([
        Filter({
          'kinds': [1],
          'limit': 1,
        }),
      ]);
      final authed = store.queryBytesWithMore(
        [
          Filter({
            'kinds': [1],
            'limit': 1,
          }),
        ],
        authenticated: {alice},
      );
      final hidden = store.queryBytesWithMore(
        [
          Filter({
            'kinds': [1],
            'limit': 1,
          }),
        ],
        hideGroups: {'group-x', 'group-y'},
      );
      expect(anon.events.single.id, hexOf('b1'));
      expect(authed.events.single.id, hexOf('b1'));
      expect(hidden.events.single.id, hexOf('b1'));
    }
  });

  test('hot cache: large author list keys exactly, gates included', () async {
    final dir = await Directory.systemTemp.createTemp('hot_cache_big');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final authors = [for (var i = 0; i < 100; i++) hexOf('big-author-$i')];
    final outsider = hexOf('big-outsider');
    store.save(ev('big-note', author: authors[50], createdAt: 1700001000));
    store.save(ev('outsider-note', author: outsider, createdAt: 1700002000));
    Filter feed(List<String> a) => Filter({
      'authors': a,
      'kinds': [1],
      'limit': 10,
    });
    // First sight leaves only the ghost, second stores,
    // third is the hit: the stored list itself.
    store.queryBytesWithMore([feed(authors)]);
    final stored = store.queryBytesWithMore([feed(authors)]);
    final hit = store.queryBytesWithMore([feed(authors)]);
    expect([for (final e in hit.events) e.id], [hexOf('big-note')]);
    expect(identical(hit.events, stored.events), isFalse);
    final hitAgain = store.queryBytesWithMore([feed(authors)]);
    expect(identical(hitAgain.events, hit.events), isTrue);
    // Same count, same first and last author, one middle
    // author swapped for the outsider: a different key,
    // serving the outsider's newer note, never the
    // cached feed.
    final swapped = [...authors];
    swapped[50] = outsider;
    final other = store.queryBytesWithMore([feed(swapped)]);
    expect([for (final e in other.events) e.id], [hexOf('outsider-note')]);
    // And the original feed still hits its own entry.
    expect(
      identical(store.queryBytesWithMore([feed(authors)]).events, hit.events),
      isTrue,
    );
    // Gates still separate entries under a large key: a
    // wrap by a listed author is cached for its recipient
    // only.
    final recipient = hexOf('big-recipient');
    store.save(
      ev(
        'big-wrap',
        author: authors[60],
        kind: 1059,
        createdAt: 1700003000,
        tags: [
          ['p', recipient],
        ],
      ),
    );
    final wraps = Filter({
      'authors': authors,
      'kinds': [1059],
      'limit': 10,
    });
    expect(
      store.queryBytesWithMore([wraps], authenticated: {recipient}).events,
      hasLength(1),
    );
    expect(store.queryBytesWithMore([wraps]).events, isEmpty);
    expect(
      store.queryBytesWithMore([wraps], authenticated: {recipient}).events,
      hasLength(1),
    );
  });
}
