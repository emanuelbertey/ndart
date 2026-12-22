// NIP-16 test over WebSocket/SQLite: treatment by kind
// range (today text in NIP-01, NIP-16 merged there).
// Regular 1000-9999 everything is stored; replaceable 0/3 and
// 10000-19999 only the newest per (pubkey, kind) remains, the
// old one arriving later does not clobber and on created_at tie
// the smaller id wins; ephemeral 20000-29999 is broadcast live
// but not stored. Another author with the same replaceable
// kind is not clobbered. NIP-11 declares 16.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-16: regular, replaceable and ephemeral by range', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final reader = await rt.connect();

    Future<Set<String>> ids(Map<String, dynamic> filter) async {
      final r = await reqUntilEose(reader, 'q-${filter.hashCode}', filter);
      expect(r.eose[0], 'EOSE', reason: '$filter -> ${r.eose}');
      return {for (final e in r.events) e['id'] as String};
    }

    // Regular (9999 edge included): two events, both remain.
    final reg1 = Event.create(
      ana,
      kind: 9999,
      content: 'regular uno',
      createdAt: now,
    );
    final reg2 = Event.create(
      ana,
      kind: 9999,
      content: 'regular dos',
      createdAt: now + 1,
    );
    expect((await publish(cAna, reg1))[2], isTrue);
    expect((await publish(cAna, reg2))[2], isTrue);
    expect(
      await ids({
        'kinds': [9999],
        'authors': [ana.publicKey],
      }),
      {reg1.id, reg2.id},
    );

    // Replaceable (10000 edge): v2 clobbers v1; an old v0 arriving
    // later does not resurrect; Beto with the same kind coexists.
    final v1 = Event.create(ana, kind: 10000, content: 'v1', createdAt: now);
    final v2 = Event.create(
      ana,
      kind: 10000,
      content: 'v2',
      createdAt: now + 10,
    );
    final v0 = Event.create(
      ana,
      kind: 10000,
      content: 'v0 viejo',
      createdAt: now - 10,
    );
    final fromBeto = Event.create(
      beto,
      kind: 10000,
      content: 'de beto',
      createdAt: now,
    );
    for (final e in [v1, v2, v0]) {
      expect((await publish(cAna, e))[2], isTrue, reason: e.content);
    }
    expect((await publish(cBeto, fromBeto))[2], isTrue);
    expect(
      await ids({
        'kinds': [10000],
      }),
      {v2.id, fromBeto.id},
    );

    // created_at tie in replaceable: the smaller id remains.
    final tieA = Event.create(
      ana,
      kind: 19999,
      content: 'empate a',
      createdAt: now,
    );
    final tieB = Event.create(
      ana,
      kind: 19999,
      content: 'empate b',
      createdAt: now,
    );
    expect((await publish(cAna, tieA))[2], isTrue);
    expect((await publish(cAna, tieB))[2], isTrue);
    final smaller = tieA.id.compareTo(tieB.id) < 0 ? tieA.id : tieB.id;
    expect(
      await ids({
        'kinds': [19999],
      }),
      {smaller},
    );

    // Ephemeral (20000 and 29999 edges): arrives live to the subscriber
    // but a later REQ does not bring it from SQLite.
    reader.send([
      'REQ',
      'vivo16',
      {
        'kinds': [20000, 29999],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');
    for (final kind in [20000, 29999]) {
      final ephemeral = Event.create(
        ana,
        kind: kind,
        content: 'efímero $kind',
        createdAt: now,
      );
      expect((await publish(cAna, ephemeral))[2], isTrue);
      final liveReceived = await reader.next();
      expect(liveReceived[0], 'EVENT');
      expect(liveReceived[2]['id'], ephemeral.id);
      expect(
        await ids({
          'ids': [ephemeral.id],
        }),
        isEmpty,
        reason: 'kind $kind must not be stored',
      );
    }
    reader.send(['CLOSE', 'vivo16']);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(16));
  });
}
