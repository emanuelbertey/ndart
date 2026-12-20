/// Broadcast with a large kinds list (session.dart): the
/// kinds union over the index cap (64) is not
/// indexed under each kind —a valid REQ brings 10 filters x
/// 1,000 kinds and multiplied the subscription reference
/// by each one— and the sub stays as no-kinds,
/// tested with matches. Semantics intact: many kinds
/// with the event kind receives, without it does not, mixed
/// no-kinds + many kinds receives via the broad one, few
/// kinds still goes through the index, replace/CLOSE drop the
/// subscription (banco/bench_difusion_kinds_grande.py).

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('large kinds: delivery, mixed, few, replace and close', () async {
    final r = await start();
    addTearDown(r.close);
    final listener = await r.connect();
    final pub = await r.connect();
    final keys = NostrKeys.generate();
    var n = 0;

    Future<void> subscribe(
        String subId, List<Map<String, dynamic>> filters) async {
      listener.send(['REQ', subId, ...filters]);
      final m = await listener.next();
      expect(m[0], 'EOSE', reason: '$subId: $m');
      expect(m[1], subId);
    }

    Future<List<String>> publishAndCollect(int kind) async {
      final ev = Event.create(keys,
          kind: kind,
          content: 'nota ${n++}',
          tags: kind == 7
              ? [
                  ['e', 'a' * 64]
                ]
              : const []);
      pub.send(['EVENT', ev.toJson()]);
      final ok = await pub.next();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
      final subs = <String>[];
      while (true) {
        final m =
            await listener.nextWithTimeout(const Duration(milliseconds: 700));
        if (m == null) return subs;
        expect(m[0], 'EVENT', reason: '$m');
        expect((m[2] as Map)['id'], ev.id);
        subs.add(m[1] as String);
      }
    }

    // 10 filters x 1,000 kinds foreign to 1 (40000..49999).
    List<Map<String, dynamic>> large({bool withOne = false}) => [
          for (var i = 0; i < 10; i++)
            {
              'kinds': [
                if (withOne && i == 0) 1,
                for (var k = 40000 + i * 1000; k < 40000 + (i + 1) * 1000; k++)
                  if (!(withOne && i == 0 && k == 40000)) k,
              ],
              'limit': 0,
            },
        ];

    await subscribe('muchos-con-1', large(withOne: true));
    await subscribe('muchos-sin-1', large());
    await subscribe('mixta', [
      {'limit': 0},
      ...large().take(1),
    ]);
    await subscribe('pocos', [
      {
        'kinds': [1, 7],
        'limit': 0
      }
    ]);

    expect(await publishAndCollect(1),
        unorderedEquals(['mixta', 'muchos-con-1', 'pocos']));
    expect(await publishAndCollect(40005),
        unorderedEquals(['mixta', 'muchos-con-1', 'muchos-sin-1']));
    expect(await publishAndCollect(7), unorderedEquals(['mixta', 'pocos']));

    // Replace many-with-1 with foreign kinds and close
    // mixed: neither receives kind 1 again.
    await subscribe('muchos-con-1', large());
    listener.send(['CLOSE', 'mixta']);
    expect(await publishAndCollect(1), ['pocos']);
  });
}
