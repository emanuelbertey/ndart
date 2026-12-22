// NIP-46 test over WebSocket: remote signing kind 24133.
//
// Client (disposable key) and signer talk really NIP-44
// encrypted: `connect` and `sign_event` go, `ack` and the
// signed event come back, and each side decrypts its own. The
// relay only routes: broadcasts live only to the authenticated
// recipient (NIP-42) —a spy authenticated as third party and a
// broad unauthenticated subscriber receive nothing, proven with
// a marker note arriving afterwards— and does not store the ephemeral
// (later REQ empty, COUNT 0). Asking 24133 without auth is
// auth-required in REQ and COUNT. Rejections without broadcasting: plaintext
// content or fake NIP-44, without `p`, two `p`, non-hex `p`,
// `p` to the author itself, http hint and leaking `e` tag.
// NIP-11 declares 46 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-46: remote signing 24133 only to auth recipient', () async {
    final rt = await start();
    addTearDown(rt.close);
    final client = NostrKeys.generate(); // disposable key
    final signer = NostrKeys.generate(); // bunker
    final spy = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cClient = await rt.connect();
    final cSigner = await rt.connect();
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

    // Asking 24133 without authenticating: AUTH + CLOSED auth-required.
    cCurious.send([
      'REQ',
      'sin-auth',
      {
        'kinds': [24133],
      },
    ]);
    expect((await cCurious.next())[0], 'AUTH');
    var m = await cCurious.next();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));
    // COUNT without auth, same.
    cCurious.send([
      'COUNT',
      'c1',
      {
        'kinds': [24133],
      },
    ]);
    expect((await cCurious.next())[0], 'AUTH');
    m = await cCurious.next();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));

    // The curious subscribes broad (without kinds) and the spy
    // authenticates as third party and asks 24133 + notes: neither of
    // the two is recipient, neither must receive the 24133.
    cCurious.send(['REQ', 'amplio', <String, dynamic>{}]);
    expect((await cCurious.next())[0], 'EOSE');
    await authenticate(cSpy, spy);
    cSpy.send([
      'REQ',
      'espia',
      {
        'kinds': [24133, 1],
      },
    ]);
    expect((await cSpy.next())[0], 'EOSE');

    // Signer and client authenticate and listen to their 24133.
    await authenticate(cSigner, signer);
    cSigner.send([
      'REQ',
      'firmante',
      {
        'kinds': [24133],
        '#p': [signer.publicKey],
      },
    ]);
    expect((await cSigner.next())[0], 'EOSE');
    await authenticate(cClient, client);
    cClient.send([
      'REQ',
      'cliente',
      {
        'kinds': [24133],
        '#p': [client.publicKey],
      },
    ]);
    expect((await cClient.next())[0], 'EOSE');

    // connect: client -> signer, really NIP-44 encrypted.
    final connect = Event.create(
      client,
      kind: 24133,
      content: encrypt(client, signer, {
        'id': 'req-1',
        'method': 'connect',
        'params': [signer.publicKey, 'secreto-1', 'sign_event:1'],
      }),
      tags: [
        ['p', signer.publicKey],
      ],
      createdAt: now,
    );
    expect((await publish(cClient, connect))[2], isTrue);
    m = await cSigner.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], connect.id);
    final request = decrypt(signer, client, m[2]['content'] as String);
    expect(request['method'], 'connect');
    expect(request['id'], 'req-1');
    print('connect decrypted by the signer: $request');

    // Marker note: if the 24133 had leaked to the spy or
    // the curious, it would arrive before the note in their queue.
    final marker = Event.create(
      client,
      kind: 1,
      content: 'marcador',
      createdAt: now + 1,
    );
    expect((await publish(cClient, marker))[2], isTrue);
    m = await cSpy.next();
    expect(m[2]['id'], marker.id, reason: 'spy does not see the 24133');
    m = await cCurious.next();
    expect(m[2]['id'], marker.id, reason: 'curious does not see the 24133');
    print('spy and curious only saw the marker note');

    // ack: signer -> client.
    final ack = Event.create(
      signer,
      kind: 24133,
      content: encrypt(signer, client, {'id': 'req-1', 'result': 'ack'}),
      tags: [
        ['p', client.publicKey],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cSigner, ack))[2], isTrue);
    m = await cClient.next();
    expect(m[2]['id'], ack.id);
    expect(decrypt(client, signer, m[2]['content'] as String), {
      'id': 'req-1',
      'result': 'ack',
    });

    // sign_event: the signer signs the requested note and returns it
    // encrypted; the client decrypts it and publishes it as its own.
    final draft = {
      'kind': 1,
      'content': 'firmado por el bunker',
      'tags': <List<String>>[],
      'created_at': now + 3,
    };
    final signEvent = Event.create(
      client,
      kind: 24133,
      content: encrypt(client, signer, {
        'id': 'req-2',
        'method': 'sign_event',
        'params': [jsonEncode(draft)],
      }),
      tags: [
        ['p', signer.publicKey, 'wss://relay.example.com'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cClient, signEvent))[2], isTrue);
    m = await cSigner.next();
    expect(m[2]['id'], signEvent.id);
    final request2 = decrypt(signer, client, m[2]['content'] as String);
    final aSign =
        jsonDecode((request2['params'] as List).single as String)
            as Map<String, dynamic>;
    final signed = Event.create(
      signer,
      kind: aSign['kind'] as int,
      content: aSign['content'] as String,
      createdAt: aSign['created_at'] as int,
    );
    final response = Event.create(
      signer,
      kind: 24133,
      content: encrypt(signer, client, {
        'id': 'req-2',
        'result': jsonEncode(signed.toJson()),
      }),
      tags: [
        ['p', client.publicKey],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cSigner, response))[2], isTrue);
    m = await cClient.next();
    final outcome = decrypt(client, signer, m[2]['content'] as String);
    final received =
        jsonDecode(outcome['result'] as String) as Map<String, dynamic>;
    expect(received['id'], signed.id);
    expect(received['pubkey'], signer.publicKey);
    print('sign_event round trip, signed note ${signed.id}');

    // Ephemeral: nothing was stored. Authenticated REQ empty and
    // authenticated COUNT at 0.
    final r = await reqUntilEose(cSigner, 'despues', {
      'kinds': [24133],
    });
    expect(r.events, isEmpty, reason: '24133 is not stored');
    cSigner.send([
      'COUNT',
      'c2',
      {
        'kinds': [24133],
      },
    ]);
    m = await cSigner.next();
    expect(m[0], 'COUNT');
    expect((m[2] as Map)['count'], 0);
    print('later REQ empty and COUNT 0: ephemeral not stored');

    // Rejections: invalid shape neither gets in nor is broadcast (the
    // signer receives none; proven at the end with another
    // marker... the signer subscription is only 24133, so
    // it is enough that the next valid one is the one that follows).
    final payload = encrypt(client, signer, {
      'id': 'x',
      'method': 'ping',
      'params': <String>[],
    });
    final invalid = <(String, String, List<List<String>>)>[
      (
        'content en texto plano',
        '{"id":"x","method":"ping","params":[]}',
        [
          ['p', signer.publicKey],
        ],
      ),
      (
        'content NIP-44 de mentira',
        'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        [
          ['p', signer.publicKey],
        ],
      ),
      ('without p tag', payload, []),
      (
        'dos tag p',
        payload,
        [
          ['p', signer.publicKey],
          ['p', spy.publicKey],
        ],
      ),
      (
        'p no hex',
        payload,
        [
          ['p', 'no-es-una-pubkey'],
        ],
      ),
      (
        'p al propio autor',
        payload,
        [
          ['p', client.publicKey],
        ],
      ),
      (
        'hint http',
        payload,
        [
          ['p', signer.publicKey, 'https://relay.example.com'],
        ],
      ),
      (
        'tag e que filtra',
        payload,
        [
          ['p', signer.publicKey],
          ['e', marker.id],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, content, tags) = invalid[i];
      final ev = Event.create(
        client,
        kind: 24133,
        content: content,
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cClient, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-46'), reason: name);
      print('rejection $name: ${ok[3]}');
    }
    // The next 24133 the signer receives is this valid ping:
    // none of the rejected ones was broadcast.
    final ping = Event.create(
      client,
      kind: 24133,
      content: payload,
      tags: [
        ['p', signer.publicKey],
      ],
      createdAt: now + 30,
    );
    expect((await publish(cClient, ping))[2], isTrue);
    m = await cSigner.next();
    expect(m[2]['id'], ping.id);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(46));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
