// NIP-04 test over WebSocket: legacy encrypted DM kind 4.
//
// The spec is deprecated in favor of NIP-17, but its security
// notice asks for AUTH relays restricting who downloads
// kind 4: here it is stored and only served to authenticated
// author/recipient (NIP-42) —live, REQ, COUNT and NEG—, asking
// without auth is auth-required and the anonymous broad filter does not see it
// (EOSE with NIP-67 `auth` hint). A spy authenticated as a
// third party does not either. The real rust-nostr example kind 4 event
// gets in (same as interop_test) and a DM to oneself.
// Rejections without storing: plaintext content, without `?iv=`, short iv,
// ciphertext not multiple of 16, non-canonical base64, without `p`, two
// `p`, non-hex `p`, http hint, two `e`, non-hex `e` and leaking
// tags (`t`, `subject`). NIP-11 declares 4 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-04: kind 4 only for auth author/recipient', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final spy = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cSpy = await rt.connect();
    final cCurious = await rt.connect();

    // NIP-04-shaped payload: 32-byte ciphertext + 16 iv, canonical
    // b64. The relay does not decrypt: shape is what it validates.
    String payload(int seed) =>
        '${base64.encode(List.filled(32, seed))}'
        '?iv=${base64.encode(List.filled(16, seed + 1))}';

    // Asking kind 4 without authenticating: AUTH + CLOSED auth-required
    // in REQ, COUNT and NEG-OPEN.
    cCurious.send([
      'REQ',
      'sin-auth',
      {
        'kinds': [4],
      },
    ]);
    expect((await cCurious.next())[0], 'AUTH');
    var m = await cCurious.next();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));
    cCurious.send([
      'COUNT',
      'c1',
      {
        'kinds': [4],
      },
    ]);
    expect((await cCurious.next())[0], 'AUTH');
    m = await cCurious.next();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));
    cCurious.send([
      'NEG-OPEN',
      'n1',
      {
        'kinds': [4],
      },
      '61',
    ]);
    expect((await cCurious.next())[0], 'AUTH');
    m = await cCurious.next();
    expect(m[0], 'NEG-ERR');
    expect(m[2], contains('auth-required'));
    print('REQ/COUNT/NEG kind 4 without auth: auth-required');

    // Broad curious without auth and spy authenticated as third party
    // listen to kind 4 + notes: neither must receive the DM.
    cCurious.send(['REQ', 'amplio', <String, dynamic>{}]);
    expect((await cCurious.next())[0], 'EOSE');
    await authenticate(cSpy, spy);
    cSpy.send([
      'REQ',
      'espia',
      {
        'kinds': [4, 1],
      },
    ]);
    expect((await cSpy.next())[0], 'EOSE');

    // Ana (author) and Beto (recipient) authenticated listen.
    await authenticate(cAna, ana);
    cAna.send([
      'REQ',
      'ana',
      {
        'kinds': [4],
      },
    ]);
    expect((await cAna.next())[0], 'EOSE');
    await authenticate(cBeto, beto);
    cBeto.send([
      'REQ',
      'beto',
      {
        'kinds': [4],
      },
    ]);
    expect((await cBeto.next())[0], 'EOSE');

    // DM ana -> beto, and reply beto -> ana with previous e.
    final dm1 = Event.create(
      ana,
      kind: 4,
      content: payload(7),
      tags: [
        ['p', beto.publicKey, 'wss://relay.example.com'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, dm1))[2], isTrue);
    m = await cBeto.next();
    expect(m[2]['id'], dm1.id, reason: 'auth recipient receives it live');
    m = await cAna.next();
    expect(m[2]['id'], dm1.id, reason: 'auth author too');
    final dm2 = Event.create(
      beto,
      kind: 4,
      content: payload(9),
      tags: [
        ['p', ana.publicKey],
        ['e', dm1.id],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, dm2))[2], isTrue);
    m = await cAna.next();
    expect(m[2]['id'], dm2.id);
    m = await cBeto.next();
    expect(m[2]['id'], dm2.id);
    print('DM round trip only between author and recipient');

    // Marker note: if the DM leaked to the spy/curious,
    // it would arrive before the note in their queue.
    final marker = Event.create(
      ana,
      kind: 1,
      content: 'marcador',
      createdAt: now + 2,
    );
    expect((await publish(cAna, marker))[2], isTrue);
    m = await cSpy.next();
    expect(m[2]['id'], marker.id, reason: 'spy does not see kind 4');
    m = await cCurious.next();
    expect(m[2]['id'], marker.id, reason: 'curious does not see kind 4');

    // Stored: Beto downloads his, Ana hers, the authenticated spy
    // downloads none and the broad curious only sees
    // the note, without auth hint (broad REQ, see nip67).
    var r = await reqUntilEose(cBeto, 'b1', {
      'kinds': [4],
      '#p': [beto.publicKey],
    });
    expect(r.events.map((e) => e['id']), [dm1.id]);
    r = await reqUntilEose(cAna, 'a1', {
      'kinds': [4],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']), [dm1.id]);
    r = await reqUntilEose(cSpy, 'e1', {
      'kinds': [4],
    });
    expect(
      r.events,
      isEmpty,
      reason: 'auth third party downloads no foreign DMs',
    );
    r = await reqUntilEose(cCurious, 'cur1', <String, dynamic>{});
    expect(r.events.map((e) => e['id']), [marker.id]);
    expect(
      r.eose,
      hasLength(2),
      reason: 'broad REQ without challenge or auth hint (audit)',
    );
    print('stored REQ: only author/recipient; EOSE auth');

    // Authenticated COUNT: Beto counts his, spy zero.
    Future<int> count(dynamic c, String id) async {
      c.send([
        'COUNT',
        id,
        {
          'kinds': [4],
        },
      ]);
      final resp = await c.next();
      expect(resp[0], 'COUNT');
      return (resp[2] as Map)['count'] as int;
    }

    expect(await count(cBeto, 'cb'), 2, reason: 'dm1 received + dm2 own');
    expect(await count(cSpy, 'ce'), 0);

    // Real example kind 4 event (rust-nostr, interop_test):
    // gets in without auth when publishing and stays stored behind the gate.
    final example = Event(
      id: '2be17aa3031bdcb006f0fce80c146dea9c1c0268b0af2398bb673365c6444d45',
      pubkey:
          'f86c44a2de95d9149b51c6a29afeabba264c18e2fa7c49de93424a0c56947785',
      createdAt: 1640839235,
      kind: 4,
      tags: const [
        [
          'p',
          '13adc511de7e1cfcf1c6b7f6365fb5a03442d7bcacf565ea57fa7770912c023d',
        ],
      ],
      content: 'uRuvYr585B80L6rSJiHocw==?iv=oh6LVqdsYYol3JfFnXTbPA==',
      sig:
          'a5d9290ef9659083c490b303eb7ee41356d8778ff19f2f91776c8dc4443388a64ffcf336e61af4c25c05ac3ae952d1ced889ed655b67790891222aaa15b99fdd',
    );
    expect(
      (await publish(cCurious, example))[2],
      isTrue,
      reason: 'real kind 4 from another client gets in',
    );
    expect(
      await count(cSpy, 'ce2'),
      0,
      reason: 'and stays behind the gate for third parties',
    );

    // DM to oneself (legacy note): valid, only Ana sees it.
    final own = Event.create(
      ana,
      kind: 4,
      content: payload(11),
      tags: [
        ['p', ana.publicKey],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, own))[2], isTrue);
    m = await cAna.next();
    expect(m[2]['id'], own.id);

    // Rejections: invalid shape neither gets in nor is stored.
    final invalid = <(String, String, List<List<String>>)>[
      (
        'content en claro',
        'hola beto',
        [
          ['p', beto.publicKey],
        ],
      ),
      (
        'sin iv',
        base64.encode(List.filled(32, 1)),
        [
          ['p', beto.publicKey],
        ],
      ),
      (
        'iv corto',
        '${base64.encode(List.filled(32, 1))}'
            '?iv=${base64.encode(List.filled(8, 2))}',
        [
          ['p', beto.publicKey],
        ],
      ),
      (
        'cifrado no múltiplo de 16',
        '${base64.encode(List.filled(20, 1))}'
            '?iv=${base64.encode(List.filled(16, 2))}',
        [
          ['p', beto.publicKey],
        ],
      ),
      (
        'base64 no canónico',
        '${base64.encode(List.filled(32, 1)).replaceAll('=', '')}'
            '?iv=${base64.encode(List.filled(16, 2))}',
        [
          ['p', beto.publicKey],
        ],
      ),
      ('without p', payload(21), []),
      (
        'dos p',
        payload(22),
        [
          ['p', beto.publicKey],
          ['p', spy.publicKey],
        ],
      ),
      (
        'p no hex',
        payload(23),
        [
          ['p', 'beto'],
        ],
      ),
      (
        'hint http',
        payload(24),
        [
          ['p', beto.publicKey, 'https://relay.example.com'],
        ],
      ),
      (
        'dos e',
        payload(25),
        [
          ['p', beto.publicKey],
          ['e', dm1.id],
          ['e', dm2.id],
        ],
      ),
      (
        'e no hex',
        payload(26),
        [
          ['p', beto.publicKey],
          ['e', 'anterior'],
        ],
      ),
      (
        'tag t que filtra',
        payload(27),
        [
          ['p', beto.publicKey],
          ['t', 'secreto'],
        ],
      ),
      (
        'subject que filtra',
        payload(28),
        [
          ['p', beto.publicKey],
          ['subject', 'hola'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, content, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 4,
        content: content,
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-04'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }
    // Nothing rejected was stored for Beto.
    expect(await count(cBeto, 'cb2'), 2);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(4));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
