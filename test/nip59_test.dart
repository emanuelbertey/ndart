// NIP-59 test over WebSocket: real gift wrap (unsigned rumor
// -> seal 13 -> wrap 1059, NIP-44 in both layers) that the
// authenticated recipient receives and opens; ephemeral 21059 only
// live to its recipient and never stored; asking/counting
// 21059 without auth = auth-required; seal 13 is not published
// loose; the recipient deletes the wrap with kind 5 and it does not
// resurrect, a third party cannot. Shape rejections without
// storing. NIP-11 declares 59 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-59: gift wrap 1059/21059, seal 13 and deletion', () async {
    final t = await start();
    final ana = NostrKeys.generate(); // recipient
    final beto = NostrKeys.generate(); // sender / third party
    final pub = await t.connect();
    final cliAna = await t.connect();
    final cliBeto = await t.connect();
    final anon = await t.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Real layers: kind 14 rumor without sig, seal 13 signed by
    // Beto encrypted for Ana, wrap 1059 from disposable key.
    final rumor = Event.create(
      beto,
      kind: 14,
      content: 'hola ana, soy beto',
      createdAt: now,
      tags: [
        ['p', ana.publicKey],
      ],
    ).toJson()..remove('sig');
    final seal = Event.create(
      beto,
      kind: 13,
      content: encryptForNip44(
        jsonEncode(rumor),
        beto.privateKey,
        ana.publicKey,
      ),
      createdAt: now - 3600,
    );
    Event makeWrap(int kind, int created) {
      final ephemeralKey = NostrKeys.generate();
      return Event.create(
        ephemeralKey,
        kind: kind,
        content: encryptForNip44(
          jsonEncode(seal.toJson()),
          ephemeralKey.privateKey,
          ana.publicKey,
        ),
        createdAt: created,
        tags: [
          ['p', ana.publicKey],
        ],
      );
    }

    final wrap = makeWrap(1059, now - 7200);
    expect((await publish(pub, wrap))[2], isTrue);

    await authenticate(cliAna, ana);
    await authenticate(cliBeto, beto);

    // Ana asks for it and opens both layers down to the rumor.
    var r = await reqUntilEose(cliAna, 'w', {
      'kinds': [1059],
    });
    expect(r.events.map((e) => e['id']), [wrap.id]);
    final sealOpen = jsonDecode(
      decryptFromNip44(
        r.events.single['content'] as String,
        ana.privateKey,
        wrap.pubkey,
      ),
    );
    expect(sealOpen['kind'], 13);
    expect(sealOpen['tags'], isEmpty);
    final rumorOpen = jsonDecode(
      decryptFromNip44(
        sealOpen['content'] as String,
        ana.privateKey,
        sealOpen['pubkey'] as String,
      ),
    );
    expect(rumorOpen['kind'], 14);
    expect(rumorOpen['content'], 'hola ana, soy beto');
    expect(rumorOpen.containsKey('sig'), isFalse);
    print('wrap 1059 opened: rumor 14 without sig from Beto to Ana');

    // Authenticated Beto is not recipient: does not see it.
    r = await reqUntilEose(cliBeto, 'w', {
      'kinds': [1059],
    });
    expect(r.events, isEmpty);

    // Ephemeral 21059: asking/counting without auth requires AUTH.
    r = await reqUntilEose(anon, 'e', {
      'kinds': [21059],
    });
    expect(r.eose[0], 'CLOSED');
    expect(r.eose[2], contains('auth-required'));
    anon.send([
      'COUNT',
      'ce',
      {
        'kinds': [21059],
      },
    ]);
    var m = await anon.next();
    if (m[0] == 'AUTH') m = await anon.next();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));

    // Live only to Ana; subscribed Beto receives nothing and the
    // 21059 is not stored to ask for it later.
    cliAna.send([
      'REQ',
      'vivo-ana',
      {
        'kinds': [21059],
      },
    ]);
    expect((await cliAna.next())[0], 'EOSE');
    cliBeto.send([
      'REQ',
      'vivo-beto',
      {
        'kinds': [21059],
      },
    ]);
    expect((await cliBeto.next())[0], 'EOSE');
    final ephemeral = makeWrap(21059, now - 60);
    expect((await publish(pub, ephemeral))[2], isTrue);
    m = await cliAna.next();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], ephemeral.id);
    r = await reqUntilEose(cliBeto, 'nada', {
      'kinds': [1],
    });
    expect(r.events, isEmpty); // not even the live 21059 reached him
    cliAna.send(['CLOSE', 'vivo-ana']);
    cliBeto.send(['CLOSE', 'vivo-beto']);
    r = await reqUntilEose(cliAna, 'despues', {
      'kinds': [21059],
    });
    expect(r.events, isEmpty);
    print('21059 live only to Ana and not stored');

    // Deletion: a third party does not delete Ana wrap; Ana does, and
    // re-publishing it does not resurrect it.
    final wrap2 = makeWrap(1059, now - 7000);
    expect((await publish(pub, wrap2))[2], isTrue);
    var ok = await publish(
      cliBeto,
      Event.create(
        beto,
        kind: 5,
        content: '',
        tags: [
          ['e', wrap2.id],
          ['k', '1059'],
        ],
      ),
    );
    expect(ok[2], isFalse);
    expect(ok[3], contains('NIP-09'));
    r = await reqUntilEose(cliAna, 'sigue', {
      'kinds': [1059],
    });
    expect(r.events.map((e) => e['id']), contains(wrap2.id));
    ok = await publish(
      cliAna,
      Event.create(
        ana,
        kind: 5,
        content: '',
        tags: [
          ['e', wrap2.id],
          ['k', '1059'],
        ],
      ),
    );
    expect(ok[2], isTrue);
    r = await reqUntilEose(cliAna, 'borrado', {
      'kinds': [1059],
    });
    expect(r.events.map((e) => e['id']), [wrap.id]);
    ok = await publish(pub, wrap2);
    expect(ok[2], isFalse);
    print('Ana deleted her wrap with kind 5 and it does not resurrect');

    // Shape rejections: none is stored.
    final payload = wrap.content;
    final version1 = base64.encode([1, ...List.filled(98, 0)]);
    final fillerBroken = base64.encode([2, ...List.filled(99, 0)]);
    final invalid = <(String, Event)>[
      (
        'sello con tags',
        Event.create(
          beto,
          kind: 13,
          content: payload,
          tags: [
            ['p', ana.publicKey],
          ],
        ),
      ),
      ('sello suelto', seal),
      (
        'wrap sin p',
        Event.create(NostrKeys.generate(), kind: 1059, content: payload),
      ),
      (
        'p roto',
        Event.create(
          NostrKeys.generate(),
          kind: 1059,
          content: payload,
          tags: [
            ['p', 'xyz'],
          ],
        ),
      ),
      (
        'p repetido',
        Event.create(
          NostrKeys.generate(),
          kind: 1059,
          content: payload,
          tags: [
            ['p', ana.publicKey],
            ['p', ana.publicKey],
          ],
        ),
      ),
      (
        'hint roto',
        Event.create(
          NostrKeys.generate(),
          kind: 1059,
          content: payload,
          tags: [
            ['p', ana.publicKey, 'https://relay.example.com'],
          ],
        ),
      ),
      (
        'content plano',
        Event.create(
          NostrKeys.generate(),
          kind: 1059,
          content: 'cifrado',
          tags: [
            ['p', ana.publicKey],
          ],
        ),
      ),
      (
        'payload versión 1',
        Event.create(
          NostrKeys.generate(),
          kind: 1059,
          content: version1,
          tags: [
            ['p', ana.publicKey],
          ],
        ),
      ),
      (
        'relleno imposible',
        Event.create(
          NostrKeys.generate(),
          kind: 1059,
          content: fillerBroken,
          tags: [
            ['p', ana.publicKey],
          ],
        ),
      ),
      (
        '21059 sin p',
        Event.create(NostrKeys.generate(), kind: 21059, content: payload),
      ),
    ];
    for (final (name, event) in invalid) {
      final okI = await publish(pub, event);
      expect(okI[2], isFalse, reason: name);
      expect(okI[3], contains('NIP-59'), reason: name);
      print('  rejection $name: ${okI[3]}');
    }
    r = await reqUntilEose(cliAna, 'final', {
      'kinds': [1059, 21059],
    });
    expect(r.events.map((e) => e['id']), [wrap.id]);

    final nips = (await t.info11())['supported_nips'] as List;
    print('supported_nips: $nips');
    expect(nips, contains(59));
    expect(nips, contains(65));
    expect(nips, contains(66));
    await t.close();
  });
}
