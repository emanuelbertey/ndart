// Exact count cache (count in sqlite_store.dart):
// repeating the same COUNT with no writes does not rescan, but
// any write —save, NIP-09 deletion, NIP-62 vanish,
// NIP-40 purge, direct DELETE like NIP-86 RPC/NIP-29 group or
// another connection on the same database— shows in the next
// count. Authenticated and hidden groups are distinct keys.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

void main() {
  test('cached count is invalidated by every write', () async {
    final dir = await Directory.systemTemp.createTemp('relay_count_cache');
    final path = '${dir.path}/relay.db';
    final store = SqliteStore.open(path);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var ts = now - 1000;
    Event note(
      NostrKeys c,
      String text, {
      int kind = 1,
      List<List<String>> tags = const [],
    }) =>
        Event.create(c, kind: kind, content: text, tags: tags, createdAt: ts++);
    int countKind1() => store.count([
      Filter({
        'kinds': [1],
      }),
    ]);

    final n1 = note(ana, 'uno');
    final n2 = note(ana, 'dos');
    store.save(n1);
    store.save(n2);
    expect(countKind1(), 2);
    expect(countKind1(), 2); // repeated: cache

    // Duplicate: does not write, the count stays.
    expect(store.save(n1), isFalse);
    expect(countKind1(), 2);

    // Saving new invalidates.
    final n3 = note(beto, 'tres');
    store.save(n3);
    expect(countKind1(), 3);
    expect(countKind1(), 3);

    // NIP-09 deletion invalidates.
    final deleted = note(
      ana,
      '',
      kind: 5,
      tags: [
        ['e', n1.id],
      ],
    );
    expect(store.applyDeletion(deleted), isNull);
    expect(countKind1(), 2);

    // Direct DELETE on the same connection (NIP-86 RPC,
    // NIP-29 moderation) invalidates too.
    store.db.execute('DELETE FROM events WHERE id = ?', [n2.id]);
    expect(countKind1(), 1);

    // Another connection on the same database (data_version).
    final other = SqliteStore.open(path);
    other.save(note(beto, 'desde otra conexión'));
    expect(countKind1(), 2);
    other.close();

    // NIP-40 purge: expires and the count drops without saving anything.
    store.save(
      note(
        ana,
        'efímera',
        tags: [
          ['expiration', '${now + 60}'],
        ],
      ),
    );
    expect(countKind1(), 3);
    expect(store.purgeExpired(now + 61), 1);
    expect(countKind1(), 2);

    // NIP-62 vanish invalidates.
    expect(store.applyVanish(beto.publicKey, now), greaterThan(0));
    expect(countKind1(), 0);

    store.close();
    await dir.delete(recursive: true);
  });

  test('authenticated and hidden groups do not share a count', () async {
    final dir = await Directory.systemTemp.createTemp('relay_count_cache2');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Kind 78 app data: only its authenticated owner counts it.
    store.save(
      Event.create(ana, kind: 78, content: 'privado', createdAt: now - 10),
    );
    // Private group message: h=grupo1 hidden from anonymous.
    store.save(
      Event.create(
        ana,
        kind: 9,
        content: 'en grupo',
        tags: [
          ['h', 'grupo1'],
        ],
        createdAt: now - 9,
      ),
    );
    final all = [Filter({})];
    expect(store.count(all), 1); // only the group one, without hiding
    expect(store.count(all, authenticated: {ana.publicKey}), 2);
    expect(store.count(all), 1); // the cache does not mix keys
    expect(store.count(all, hideGroups: {'grupo1'}), 0);
    expect(
      store.count(all, authenticated: {ana.publicKey}, hideGroups: {'grupo1'}),
      1,
    );
    expect(store.count(all), 1);
    store.close();
    await dir.delete(recursive: true);
  });

  test('big-list count key: exact parts, gates, invalidation', () async {
    final dir = await Directory.systemTemp.createTemp('relay_count_cache3');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var ts = now - 1000;
    void save(NostrKeys c, int kind, [List<List<String>> tags = const []]) =>
        store.save(
          Event.create(
            c,
            kind: kind,
            content: 'x',
            tags: tags,
            createdAt: ts++,
          ),
        );
    save(ana, 1);
    save(ana, 1);
    save(beto, 1);
    save(beto, 1);
    save(beto, 1);
    save(ana, 78); // private: only authenticated ana counts it
    save(ana, 9, [
      ['h', 'grupo1'],
    ]); // private group message
    // 101 authors: ana first, beto in the middle, absent
    // hex64 everywhere else, an absent author last.
    String absent(int i) => i.toRadixString(16).padLeft(64, '0');
    final authors = [
      ana.publicKey,
      for (var i = 1; i < 50; i++) absent(i),
      beto.publicKey,
      for (var i = 50; i < 99; i++) absent(i),
      absent(999),
    ];
    // Same length, same first/last, middle author swapped
    // for an absent one: a key hashed by ends alone would
    // serve the first count for the second.
    final swapped = [...authors]..[50] = absent(500);
    List<Filter> feed(List<String> a, List<int> kinds) => [
      Filter({'authors': a, 'kinds': kinds}),
    ];
    expect(store.count(feed(authors, [1])), 5);
    expect(store.count(feed(authors, [1])), 5); // repeated: cache
    // cachedCount names the same entry, and only it: the
    // swapped feed was never counted, so it has no entry
    // to answer from (the entry answers within its second,
    // so retry a boundary crossing instead of flaking).
    var named = false;
    for (var attempt = 0; attempt < 3 && !named; attempt++) {
      store.count(feed(authors, [1]));
      if (store.cachedCount(feed(authors, [1])) == 5) {
        expect(store.cachedCount(feed(swapped, [1])), isNull);
        named = true;
      }
    }
    expect(named, isTrue);
    expect(store.count(feed(swapped, [1])), 2);
    expect(store.count(feed(authors, [1])), 5);
    // Empty ids against absent ids under the big key.
    expect(
      store.count([
        Filter({
          'authors': authors,
          'kinds': [1],
          'ids': <String>[],
        }),
      ]),
      0,
    );
    expect(store.count(feed(authors, [1])), 5);
    // The private gate does not cross under the big key.
    expect(store.count(feed(authors, [78])), 0);
    expect(store.count(feed(authors, [78]), authenticated: {ana.publicKey}), 1);
    expect(store.count(feed(authors, [78])), 0);
    // Nor the hidden-group gate.
    expect(store.count(feed(authors, [9])), 1);
    expect(store.count(feed(authors, [9]), hideGroups: {'grupo1'}), 0);
    expect(store.count(feed(authors, [9])), 1);
    // A write invalidates the big entry like any other.
    save(ana, 1);
    expect(store.count(feed(authors, [1])), 6);
    expect(store.count(feed(swapped, [1])), 3);
    store.close();
    await dir.delete(recursive: true);
  });
}
