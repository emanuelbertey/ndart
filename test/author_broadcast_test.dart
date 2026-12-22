// Broadcast indexed by author (session.dart): a subscription
// where every filter asks for exact `authors` is only a
// candidate for events by those authors, instead of being tested
// on every event of its kind (banco/bench_difusion_autor.py).
// Semantics intact: exact author and no-kinds with author
// receive, foreign author does not, mixed author+broad receives via the
// broad one, many authors (over the index cap) receives
// by kind, replace/CLOSE drop the subscription from the index.

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('author index: delivery, mixed, many, replace and close', () async {
    final r = await start();
    addTearDown(r.close);
    final listener = await r.connect();
    final pub = await r.connect();
    final keys = NostrKeys.generate();
    final author = keys.publicKey;
    final foreign = 'f' * 64;
    var n = 0;

    Future<void> subscribe(
      String subId,
      List<Map<String, dynamic>> filters,
    ) async {
      listener.send(['REQ', subId, ...filters]);
      final m = await listener.next();
      expect(m[0], 'EOSE', reason: '$subId: $m');
      expect(m[1], subId);
    }

    Future<List<String>> publishAndCollect(int kind) async {
      final ev = Event.create(
        keys,
        kind: kind,
        content: 'nota ${n++}',
        tags: [
          ['e', 'a' * 64],
        ],
      );
      pub.send(['EVENT', ev.toJson()]);
      final ok = await pub.next();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
      final subs = <String>[];
      while (true) {
        final m = await listener.nextWithTimeout(
          const Duration(milliseconds: 700),
        );
        if (m == null) return subs;
        expect(m[0], 'EVENT', reason: '$m');
        expect((m[2] as Map)['id'], ev.id);
        subs.add(m[1] as String);
      }
    }

    await subscribe('autor', [
      {
        'kinds': [1],
        'authors': [author],
        'limit': 0,
      },
    ]);
    await subscribe('ajeno', [
      {
        'kinds': [1],
        'authors': [foreign],
        'limit': 0,
      },
    ]);
    await subscribe('sin-kinds-autor', [
      {
        'authors': [author],
        'limit': 0,
      },
    ]);
    // Mixed: one filter by foreign author and another broad kinds[7]:
    // not author-indexable, the kind 7 still reaches it.
    await subscribe('mixta', [
      {
        'authors': [foreign],
        'limit': 0,
      },
      {
        'kinds': [7],
        'limit': 0,
      },
    ]);
    // Many authors (over the index cap): still by kind.
    await subscribe('muchos', [
      {
        'kinds': [1],
        'authors': [
          author,
          for (var i = 1; i <= 40; i++) i.toRadixString(16).padLeft(64, '0'),
        ],
        'limit': 0,
      },
    ]);

    expect(
      await publishAndCollect(1),
      unorderedEquals(['autor', 'muchos', 'sin-kinds-autor']),
    );
    expect(
      await publishAndCollect(7),
      unorderedEquals(['mixta', 'sin-kinds-autor']),
    );

    // Replace author with foreign and close no-kinds-author:
    // neither receives again.
    await subscribe('autor', [
      {
        'kinds': [1],
        'authors': [foreign],
        'limit': 0,
      },
    ]);
    listener.send(['CLOSE', 'sin-kinds-autor']);
    expect(await publishAndCollect(1), ['muchos']);
  });
}
