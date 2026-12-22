// Broadcast indexed by id (session.dart): a subscription
// where every filter asks for exact `ids` is only a
// candidate for the event with that id, instead of being tested on
// every event as «no kinds» (banco/bench_difusion_id.py).
// Semantics intact: exact id and no-kinds with id receive,
// foreign id does not, mixed id+broad receives via the broad one,
// many ids (over the index cap) receives by
// kind/no kinds, union of two filters delivers each id,
// `ids: []` does not receive, replace/CLOSE drop the
// subscription from the index.

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('id index: delivery, mixed, many, union, replace and close', () async {
    final r = await start();
    addTearDown(r.close);
    final listener = await r.connect();
    final pub = await r.connect();
    final keys = NostrKeys.generate();
    final foreign = 'b' * 64;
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

    Future<List<String>> publishAndCollect(Event ev) async {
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

    Event note() => Event.create(keys, kind: 1, content: 'nota ${n++}');
    // Pre-created events: the sub by id needs the id
    // before the event is published.
    final ev1 = note();
    final ev2 = note();
    final ev3 = note();
    final ev4 = note();

    await subscribe('id', [
      {
        'kinds': [1],
        'ids': [ev1.id],
        'limit': 0,
      },
    ]);
    await subscribe('ajeno', [
      {
        'ids': [foreign],
        'limit': 0,
      },
    ]);
    await subscribe('sin-kinds-id', [
      {
        'ids': [ev1.id],
        'limit': 0,
      },
    ]);
    // Mixed: one filter by foreign id and another broad kinds[7]:
    // not all ask for ids, not id-indexable; the kind 7
    // still reaches it.
    await subscribe('mixta', [
      {
        'ids': [foreign],
        'limit': 0,
      },
      {
        'kinds': [7],
        'limit': 0,
      },
    ]);
    // Many ids (over the index cap): still by
    // kind/no kinds.
    await subscribe('muchos', [
      {
        'ids': [
          ev1.id,
          for (var i = 1; i <= 40; i++) i.toRadixString(16).padLeft(64, '0'),
        ],
        'limit': 0,
      },
    ]);
    // Two filters with ids: indexable by the union.
    await subscribe('union', [
      {
        'ids': [ev1.id],
        'limit': 0,
      },
      {
        'ids': [ev2.id],
        'limit': 0,
      },
    ]);
    await subscribe('vacia', [
      {'ids': <String>[], 'limit': 0},
    ]);
    await subscribe('reemplazo', [
      {
        'ids': [ev3.id],
        'limit': 0,
      },
    ]);
    await subscribe('cierre', [
      {
        'ids': [ev4.id],
        'limit': 0,
      },
    ]);

    expect(
      await publishAndCollect(ev1),
      unorderedEquals(['id', 'muchos', 'sin-kinds-id', 'union']),
    );
    expect(await publishAndCollect(ev2), ['union']);
    // Kind 7 without requested id: only mixed, via its broad filter.
    final reaction = Event.create(
      keys,
      kind: 7,
      content: '+',
      tags: [
        ['e', 'a' * 64],
      ],
    );
    expect(await publishAndCollect(reaction), ['mixta']);

    // Replace replacement with foreign id and close closure:
    // ev3 and ev4 no longer reach anyone.
    await subscribe('reemplazo', [
      {
        'ids': [foreign],
        'limit': 0,
      },
    ]);
    listener.send(['CLOSE', 'cierre']);
    expect(await publishAndCollect(ev3), isEmpty);
    expect(await publishAndCollect(ev4), isEmpty);
  });
}
