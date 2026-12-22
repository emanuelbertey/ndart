// NIP-78 test over WebSocket: app data 30078 (addressable,
// d tag = app/context, replaces) and 78 (several, grouped by
// tag) only get in and are served with the owner authenticated
// (NIP-42): publishing without auth or as another = OK auth-required;
// REQ/COUNT/NEG-OPEN asking 78/30078 without auth = auth-required;
// authenticated as another, foreign stuff is neither served nor counted,
// not in broad filters nor live. Rejections: 30078 without
// d / empty d / two d. NIP-11 declares 78 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

Future<List<dynamic>> count(
  WsClient c,
  String id,
  Map<String, dynamic> filter,
) async {
  c.send(['COUNT', id, filter]);
  var m = await c.next();
  if (m[0] == 'AUTH') m = await c.next();
  return m;
}

void main() {
  test('NIP-78: app data 78/30078 only for its owner', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cAnon = await rt.connect();

    final settings = Event.create(
      ana,
      kind: 30078,
      content: jsonEncode({'tema': 'oscuro'}),
      tags: [
        ['d', 'miapp:ajustes'],
      ],
      createdAt: now,
    );

    // 1) Without auth it does not get in, is not asked, is not counted, is not
    // reconciled: everything auth-required with challenge.
    var ok = await publish(cAna, settings);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));
    expect(ok[3], contains('NIP-78'));
    print('publish without auth: $ok');

    var r = await reqUntilEose(cAnon, 'q-anon', {
      'kinds': [30078],
    });
    expect(r.events, isEmpty);
    expect(r.eose[0], 'CLOSED');
    expect(r.eose[2], contains('auth-required'));

    final closed = await count(cAnon, 'c-anon', {
      'kinds': [78, 30078],
    });
    expect(closed[0], 'CLOSED');
    expect(closed[2], contains('auth-required'));

    cAnon.send([
      'NEG-OPEN',
      'neg-anon',
      {
        'kinds': [30078],
      },
      '61',
    ]);
    var m = await cAnon.next();
    if (m[0] == 'AUTH') m = await cAnon.next();
    expect(m[0], 'NEG-ERR');
    expect(m[2], contains('auth-required'));
    print('NEG-OPEN without auth: $m');

    // 2) Authenticated owner: 30078 gets in, is updated and
    // replaces; two 78 of the same group coexist.
    await authenticate(cAna, ana);
    expect((await publish(cAna, settings))[2], isTrue);
    final settings2 = Event.create(
      ana,
      kind: 30078,
      content: jsonEncode({'tema': 'claro'}),
      tags: [
        ['d', 'miapp:ajustes'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cAna, settings2))[2], isTrue);
    final notes = [
      for (var i = 0; i < 2; i++)
        Event.create(
          ana,
          kind: 78,
          content: 'dato $i',
          tags: [
            ['d', 'miapp:notas'],
          ],
          createdAt: now + 2 + i,
        ),
    ];
    for (final n in notes) {
      expect((await publish(cAna, n))[2], isTrue);
    }

    r = await reqUntilEose(cAna, 'q-ana', {
      'kinds': [78, 30078],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      settings2.id,
      notes[0].id,
      notes[1].id,
    });
    r = await reqUntilEose(cAna, 'q-d', {
      'kinds': [30078],
      '#d': ['miapp:ajustes'],
    });
    expect(r.events.map((e) => e['id']), [settings2.id]);
    print('owner sees: current 30078 + 2x78, by #d 1');

    // 3) Another authenticated: foreign stuff is neither served nor counted
    // for him, not asking by author nor in broad filter.
    await authenticate(cBeto, beto);
    r = await reqUntilEose(cBeto, 'q-beto', {
      'kinds': [78, 30078],
      'authors': [ana.publicKey],
    });
    expect(r.events, isEmpty);
    expect(r.eose[0], 'EOSE');
    r = await reqUntilEose(cBeto, 'q-amplio', {
      'authors': [ana.publicKey],
    });
    expect(r.events, isEmpty);
    final account = await count(cBeto, 'c-beto', {
      'kinds': [78, 30078],
    });
    expect(account[0], 'COUNT');
    expect(account[2]['count'], 0);
    final accountAna = await count(cAna, 'c-ana', {
      'kinds': [78, 30078],
    });
    expect(accountAna[2]['count'], 3);
    print('COUNT beto=0 ana=3');

    // 4) Live neither: Beto subscribed to 78/1 does not receive
    // Ana new 78, does receive the public note that follows.
    cBeto.send([
      'REQ',
      'vivo',
      {
        'kinds': [78, 1],
      },
    ]);
    // EOSE with possible auth hint: Ana stored stuff is 78/30078
    // and stayed hidden for Beto.
    expect((await cBeto.next())[0], 'EOSE');
    final note78 = Event.create(
      ana,
      kind: 78,
      content: 'dato vivo',
      tags: [
        ['d', 'miapp:notas'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cAna, note78))[2], isTrue);
    final public = Event.create(
      ana,
      kind: 1,
      content: 'hola a todos',
      createdAt: now + 11,
    );
    expect((await publish(cAna, public))[2], isTrue);
    m = await cBeto.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], public.id);
    print('live beto only received the public note');
    cBeto.send(['CLOSE', 'vivo']);

    // 5) Authenticated as another does not publish foreign stuff either.
    final foreign = Event.create(
      ana,
      kind: 78,
      content: 'robado',
      createdAt: now + 12,
    );
    ok = await publish(cBeto, foreign);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));

    // 6) Malformed 30078: without d, empty d, two d.
    final invalid = <(String, List<List<String>>)>[
      ('without d', []),
      (
        'd vacío',
        [
          ['d', ''],
        ],
      ),
      (
        'dos d',
        [
          ['d', 'a'],
          ['d', 'b'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final ev = Event.create(
        ana,
        kind: 30078,
        content: '{}',
        tags: invalid[i].$2,
        createdAt: now + 20 + i,
      );
      ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: invalid[i].$1);
      expect(ok[3], contains('NIP-78'), reason: invalid[i].$1);
      print('rejection ${invalid[i].$1}: ${ok[3]}');
    }

    // The valid stuff stays: current 30078 + 3x78 from Ana.
    r = await reqUntilEose(cAna, 'q-final', {
      'kinds': [78, 30078],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      settings2.id,
      notes[0].id,
      notes[1].id,
      note78.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(78));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
