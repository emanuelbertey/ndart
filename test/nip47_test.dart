// NIP-47 test over WebSocket: Wallet Connect.
//
// Public replaceable info 13194 (capabilities + encryption +
// extensions, edit clobbers the previous one); request 23194
// `pay_invoice` really NIP-44 encrypted to the service, which
// decrypts it and answers 23195 with `e` tag to the request; legacy
// request without `encryption` tag with NIP-04 shape; notification
// 23197 NIP-44. The relay only routes private stuff to its
// authenticated recipient (NIP-42) —spy authenticated as
// third party and broad unauthenticated curious receive nothing,
// proven with marker note— and does not store ephemerals (later
// REQ empty, COUNT 0). Asking 23194 without auth is
// auth-required in REQ and COUNT. Rejections without broadcasting or
// storing: info with invalid capability/scheme/extension or
// foreign tag, plaintext request, scheme not matching
// the payload, without `p`, two `p`, `p` to the author, `e` tag in
// request, response without `e`, notification 23196 declared
// NIP-44. NIP-11 declares 47 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-47: wallet 13194/23194/23195 only to auth recipient', () async {
    final rt = await start();
    addTearDown(rt.close);
    final client = NostrKeys.generate(); // connection key
    final service = NostrKeys.generate(); // wallet service
    final spy = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cClient = await rt.connect();
    final cService = await rt.connect();
    final cSpy = await rt.connect();
    final cCurious = await rt.connect();

    String encrypt(NostrKeys from, NostrKeys to, Object request) =>
        encryptForNip44(jsonEncode(request), from.privateKey, to.publicKey);
    Map<String, dynamic> decrypt(
      NostrKeys me,
      NostrKeys other,
      String payload,
    ) =>
        jsonDecode(decryptFromNip44(payload, me.privateKey, other.publicKey))
            as Map<String, dynamic>;
    // Legacy NIP-04 shape: base64(ciphertext multiple of 16)?iv=base64(16).
    final payloadNip04 =
        '${base64.encode(List.filled(32, 7))}?iv=${base64.encode(List.filled(16, 3))}';

    // Asking 23194 without authenticating: AUTH + CLOSED auth-required.
    cCurious.send([
      'REQ',
      'sin-auth',
      {
        'kinds': [23194],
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
        'kinds': [23195],
      },
    ]);
    expect((await cCurious.next())[0], 'AUTH');
    m = await cCurious.next();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));

    // Broad curious without auth and spy authenticated as third party.
    cCurious.send(['REQ', 'amplio', <String, dynamic>{}]);
    expect((await cCurious.next())[0], 'EOSE');
    await authenticate(cSpy, spy);
    cSpy.send([
      'REQ',
      'espia',
      {
        'kinds': [23194, 23195, 23197, 1],
      },
    ]);
    expect((await cSpy.next())[0], 'EOSE');

    // Service and client authenticate and listen to their own.
    await authenticate(cService, service);
    cService.send([
      'REQ',
      'servicio',
      {
        'kinds': [23194],
        '#p': [service.publicKey],
      },
    ]);
    expect((await cService.next())[0], 'EOSE');
    await authenticate(cClient, client);
    cClient.send([
      'REQ',
      'cliente',
      {
        'kinds': [23195, 23197],
        '#p': [client.publicKey],
      },
    ]);
    expect((await cClient.next())[0], 'EOSE');

    // Spec example info 13194, public: even the broad
    // curious sees it, and the edit replaces the previous one.
    final info = Event.create(
      service,
      kind: 13194,
      content: 'pay_invoice get_balance get_info make_invoice lookup_invoice',
      tags: [
        ['encryption', 'nip44_v2 nip04'],
        ['extensions', '02 03 04 06 07 08'],
      ],
      createdAt: now,
    );
    expect((await publish(cService, info))[2], isTrue);
    m = await cCurious.next();
    expect(m[2]['id'], info.id, reason: 'info is public');
    final info2 = Event.create(
      service,
      kind: 13194,
      content: 'pay_invoice get_balance notifications',
      tags: [
        ['encryption', 'nip44_v2'],
        ['notifications', 'payment_received payment_sent'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cService, info2))[2], isTrue);
    m = await cCurious.next();
    expect(m[2]['id'], info2.id);
    final rInfo = await reqUntilEose(cCurious, 'info', {
      'kinds': [13194],
      'authors': [service.publicKey],
    });
    expect(rInfo.events.map((e) => e['id']), [
      info2.id,
    ], reason: '13194 replaceable: only the last one');
    print('info 13194 public and replaced by the edit');

    // pay_invoice request really NIP-44 encrypted.
    final requestEv = Event.create(
      client,
      kind: 23194,
      content: encrypt(client, service, {
        'method': 'pay_invoice',
        'params': {'invoice': 'lnbc50n1...', 'amount': 5000},
      }),
      tags: [
        ['encryption', 'nip44_v2'],
        ['p', service.publicKey],
        ['expiration', '${now + 600}'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cClient, requestEv))[2], isTrue);
    m = await cService.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], requestEv.id);
    final request = decrypt(service, client, m[2]['content'] as String);
    expect(request['method'], 'pay_invoice');
    expect((request['params'] as Map)['amount'], 5000);
    print('pay_invoice decrypted by the service: $request');

    // Marker: if private stuff leaked, it would arrive first.
    final marker = Event.create(
      client,
      kind: 1,
      content: 'marcador',
      createdAt: now + 3,
    );
    expect((await publish(cClient, marker))[2], isTrue);
    m = await cSpy.next();
    expect(m[2]['id'], marker.id, reason: 'spy does not see the 23194');
    m = await cCurious.next();
    expect(m[2]['id'], marker.id, reason: 'curious does not see the 23194');

    // Response 23195 with e to the request, NIP-44 encrypted.
    final responseEv = Event.create(
      service,
      kind: 23195,
      content: encrypt(service, client, {
        'result_type': 'pay_invoice',
        'error': null,
        'result': {'preimage': '0123456789abcdef', 'fees_paid': 12},
      }),
      tags: [
        ['p', client.publicKey],
        ['e', requestEv.id],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cService, responseEv))[2], isTrue);
    m = await cClient.next();
    expect(m[2]['id'], responseEv.id);
    final response = decrypt(client, service, m[2]['content'] as String);
    expect(response['result_type'], 'pay_invoice');
    expect((response['result'] as Map)['fees_paid'], 12);
    print('response decrypted by the client: $response');

    // Legacy request without encryption tag = NIP-04 by shape.
    final legacy = Event.create(
      client,
      kind: 23194,
      content: payloadNip04,
      tags: [
        ['p', service.publicKey],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cClient, legacy))[2], isTrue);
    m = await cService.next();
    expect(m[2]['id'], legacy.id, reason: 'legacy NIP-04 arrives');

    // Notification 23197 NIP-44 to the client.
    final notif = Event.create(
      service,
      kind: 23197,
      content: encrypt(service, client, {
        'notification_type': 'payment_received',
        'notification': {'amount': 5000},
      }),
      tags: [
        ['p', client.publicKey],
      ],
      createdAt: now + 6,
    );
    expect((await publish(cService, notif))[2], isTrue);
    m = await cClient.next();
    expect(m[2]['id'], notif.id);
    expect(
      decrypt(client, service, m[2]['content'] as String)['notification_type'],
      'payment_received',
    );

    // Ephemerals: no private stuff was stored.
    final r = await reqUntilEose(cService, 'despues', {
      'kinds': [23194, 23195, 23197],
    });
    expect(r.events, isEmpty, reason: '23194/23195/23197 are not stored');
    cService.send([
      'COUNT',
      'c2',
      {
        'kinds': [23194],
      },
    ]);
    m = await cService.next();
    expect(m[0], 'COUNT');
    expect((m[2] as Map)['count'], 0);
    print('later REQ empty and COUNT 0: ephemerals not stored');

    // Rejections: neither get in nor broadcast nor clobber the info.
    final payload44 = encrypt(client, service, {
      'method': 'get_balance',
      'params': <String, dynamic>{},
    });
    final invalid = <(String, int, String, List<List<String>>)>[
      ('info capability with uppercase', 13194, 'Pay_invoice', []),
      ('info capacidad repetida', 13194, 'pay_invoice pay_invoice', []),
      ('info without capabilities', 13194, '', []),
      (
        'info esquema desconocido',
        13194,
        'pay_invoice',
        [
          ['encryption', 'nip44'],
        ],
      ),
      (
        'info extensión no numérica',
        13194,
        'pay_invoice',
        [
          ['extensions', 'notificaciones'],
        ],
      ),
      (
        'info tag ajeno',
        13194,
        'pay_invoice',
        [
          ['p', client.publicKey],
        ],
      ),
      (
        'pedido texto plano',
        23194,
        '{"method":"pay_invoice","params":{}}',
        [
          ['encryption', 'nip44_v2'],
          ['p', service.publicKey],
        ],
      ),
      (
        'pedido nip44 con payload nip04',
        23194,
        payloadNip04,
        [
          ['encryption', 'nip44_v2'],
          ['p', service.publicKey],
        ],
      ),
      (
        'pedido nip04 con payload nip44',
        23194,
        payload44,
        [
          ['encryption', 'nip04'],
          ['p', service.publicKey],
        ],
      ),
      (
        'pedido esquema doble',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2 nip04'],
          ['p', service.publicKey],
        ],
      ),
      (
        'pedido sin p',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2'],
        ],
      ),
      (
        'pedido dos p',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', service.publicKey],
          ['p', spy.publicKey],
        ],
      ),
      (
        'pedido p al autor',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', client.publicKey],
        ],
      ),
      (
        'pedido con tag e',
        23194,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', service.publicKey],
          ['e', marker.id],
        ],
      ),
      (
        'respuesta sin e',
        23195,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', client.publicKey],
        ],
      ),
      (
        'notificación 23196 declarada nip44',
        23196,
        payload44,
        [
          ['encryption', 'nip44_v2'],
          ['p', client.publicKey],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final author = kind == 13194 || kind == 23195 || kind == 23196
          ? service
          : client;
      final ev = Event.create(
        author,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(kind == 23194 ? cClient : cService, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-47'), reason: name);
      print('rejection $name: ${ok[3]}');
    }
    // The valid info is still the last stored and the
    // next request the service receives is this valid one:
    // no rejected one was stored or broadcast.
    final rInfo2 = await reqUntilEose(cCurious, 'info2', {
      'kinds': [13194],
      'authors': [service.publicKey],
    });
    expect(rInfo2.events.map((e) => e['id']), [info2.id]);
    final valid = Event.create(
      client,
      kind: 23194,
      content: payload44,
      tags: [
        ['encryption', 'nip44_v2'],
        ['p', service.publicKey],
      ],
      createdAt: now + 40,
    );
    expect((await publish(cClient, valid))[2], isTrue);
    m = await cService.next();
    expect(m[2]['id'], valid.id);

    final info11 = await rt.info11();
    print('supported_nips: ${info11['supported_nips']}');
    expect(info11['supported_nips'], contains(47));
    expect(info11['supported_nips'], contains(65));
    expect(info11['supported_nips'], contains(66));
  });
}
