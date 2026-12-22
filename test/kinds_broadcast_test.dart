// Broadcast indexed by kind (session.dart): broadcast only
// tests candidate subscriptions of the event kind plus
// those without `kinds`, instead of all live ones
// (banco/bench_difusion_kinds.py). Semantics intact: wildcard
// receives, mixed (with and without kinds) receives once,
// `kinds: []` does not receive, replace/CLOSE/rejected REQ drop
// the subscription from the index.

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('kind index: delivery, replace, close and rejection', () async {
    final r = await start();
    addTearDown(r.close);
    final listener = await r.connect();
    final pub = await r.connect();
    final keys = NostrKeys.generate();
    var n = 0;

    Future<void> subscribe(
      String subId,
      List<Map<String, dynamic>> filters, {
      bool rejected = false,
    }) async {
      listener.send(['REQ', subId, ...filters]);
      final m = await listener.next();
      expect(m[0], rejected ? 'CLOSED' : 'EOSE', reason: '$subId: $m');
      expect(m[1], subId);
    }

    /// Publishes an event and collects the listener's live EVENTs
    /// until it goes quiet 700 ms: returns the subIds.
    Future<List<String>> publishAndCollect(int kind) async {
      // Tag e: kind 7 (NIP-25 reaction) requires it.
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

    await subscribe('ajena', [
      {
        'kinds': [7],
        'limit': 0,
      },
    ]);
    await subscribe('comodin', [
      {'limit': 0},
    ]);
    await subscribe('mixta', [
      {
        'kinds': [7],
        'limit': 0,
      },
      {'limit': 0},
    ]);
    await subscribe('vacia', [
      {'kinds': <int>[], 'limit': 0},
    ]);

    // Kind 1: wildcard and mixed (via its no-kinds filter), once
    // each; foreign and empty do not.
    expect(await publishAndCollect(1), unorderedEquals(['comodin', 'mixta']));
    // Kind 7: foreign, wildcard and mixed — mixed is indexed in
    // both sets and is not duplicated.
    expect(
      await publishAndCollect(7),
      unorderedEquals(['ajena', 'comodin', 'mixta']),
    );

    // Replace wildcard with kinds[7]: kind 1 no longer reaches it.
    await subscribe('comodin', [
      {
        'kinds': [7],
        'limit': 0,
      },
    ]);
    expect(await publishAndCollect(1), ['mixta']);

    // CLOSE drops mixed from the index.
    listener.send(['CLOSE', 'mixta']);
    expect(await publishAndCollect(1), isEmpty);
    expect(await publishAndCollect(7), unorderedEquals(['ajena', 'comodin']));

    // A rejected REQ with the same subId also drops the sub.
    await subscribe('ajena', [
      {'kinds': 'no-es-lista'},
    ], rejected: true);
    expect(await publishAndCollect(7), ['comodin']);
  });
}
