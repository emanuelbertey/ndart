// Tag-indexed broadcast (session.dart): a subscription
// where every filter shares a tag letter is only a
// candidate for events carrying that letter with a value from
// the union, instead of being tested on every event of its kind
// (banco/bench_difusion_tag.py). Semantics intact: exact tag
// and no-kinds with tag receive, foreign tag does not, mixed
// tag+broad receives through the broad, many values (over the
// index cap) receives by kind, union of two filters and
// event with both values delivers only once, `#t: []`
// does not receive, replacing/CLOSE drop the subscription from the index.

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test(
    'tag index: delivery, mixed, many, union, replacement and close',
    () async {
      final r = await start();
      addTearDown(r.close);
      final listener = await r.connect();
      final pub = await r.connect();
      final keys = NostrKeys.generate();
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

      Future<List<String>> publishAndCollect(
        int kind, {
        List<List<String>>? tags,
      }) async {
        final ev = Event.create(
          keys,
          kind: kind,
          content: 'nota ${n++}',
          tags:
              tags ??
              [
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

      await subscribe('tag', [
        {
          'kinds': [1],
          '#t': ['nostr'],
          'limit': 0,
        },
      ]);
      await subscribe('ajeno', [
        {
          'kinds': [1],
          '#t': ['ajeno'],
          'limit': 0,
        },
      ]);
      await subscribe('sin-kinds-tag', [
        {
          '#t': ['nostr'],
          'limit': 0,
        },
      ]);
      // Mixed: one filter by foreign tag and another broad kinds[7]:
      // they share no letter, not tag-indexable; the kind 7
      // still reaches it.
      await subscribe('mixta', [
        {
          '#t': ['ajeno'],
          'limit': 0,
        },
        {
          'kinds': [7],
          'limit': 0,
        },
      ]);
      // Many values (over the index cap): still by kind.
      await subscribe('muchos', [
        {
          'kinds': [1],
          '#t': ['nostr', for (var i = 0; i < 40; i++) 'tema$i'],
          'limit': 0,
        },
      ]);
      // Two filters with the same letter: indexable by the union.
      await subscribe('union', [
        {
          'kinds': [1],
          '#t': ['nostr'],
          'limit': 0,
        },
        {
          'kinds': [1],
          '#t': ['bitcoin'],
          'limit': 0,
        },
      ]);
      await subscribe('vacia', [
        {
          'kinds': [1],
          '#t': <String>[],
          'limit': 0,
        },
      ]);

      expect(
        await publishAndCollect(
          1,
          tags: [
            ['t', 'nostr'],
          ],
        ),
        unorderedEquals(['muchos', 'sin-kinds-tag', 'tag', 'union']),
      );
      // Event with both union values: union once.
      expect(
        await publishAndCollect(
          1,
          tags: [
            ['t', 'nostr'],
            ['t', 'bitcoin'],
          ],
        ),
        unorderedEquals(['muchos', 'sin-kinds-tag', 'tag', 'union']),
      );
      expect(
        await publishAndCollect(
          1,
          tags: [
            ['t', 'otro'],
          ],
        ),
        isEmpty,
      );
      expect(
        await publishAndCollect(
          7,
          tags: [
            ['e', 'a' * 64],
            ['t', 'nostr'],
          ],
        ),
        unorderedEquals(['mixta', 'sin-kinds-tag']),
      );

      // Replacing tag with foreign and closing no-kinds-tag.
      await subscribe('tag', [
        {
          'kinds': [1],
          '#t': ['ajeno'],
          'limit': 0,
        },
      ]);
      listener.send(['CLOSE', 'sin-kinds-tag']);
      expect(
        await publishAndCollect(
          1,
          tags: [
            ['t', 'nostr'],
          ],
        ),
        unorderedEquals(['muchos', 'union']),
      );
    },
  );
}
