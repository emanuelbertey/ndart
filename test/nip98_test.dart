// NIP-98 HTTP authorization kind 27235 test, exercised against the
// NIP-86 RPC (only authorized HTTP endpoint of the relay): valid
// admin token gets in (u ws and http, with query), and rejected
// 401 the expired/future token, from another method, another URL/query,
// payload from another body or absent, non-empty content, duplicate
// tags, broken signature and non-admin signer. Publishing 27235
// over WebSocket is rejected and not broadcast (not giving away the token).
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-98: valid and invalid HTTP token 27235', () async {
    final admin = NostrKeys.generate();
    final t = await start(admins: {admin.publicKey});
    final cli = await t.connect();
    // Fresh on each use: with a fixed `now`, the future case
    // (+61 s) stops being future if the test takes over 1 s.
    int now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // RPC POST with the token built; returns the HTTP status.
    Future<int> rpc({
      String path = '/',
      String? u,
      String method = 'POST',
      String? payload,
      bool withoutPayload = false,
      String content = '',
      int? createdAt,
      NostrKeys? who,
      List<List<String>>? tagsExtra,
      bool breakSignature = false,
      String body = '{"method":"supportedmethods","params":[]}',
    }) async {
      final tags = <List<String>>[
        ['u', u ?? 'ws://127.0.0.1:${t.port}$path'],
        ['method', method],
        if (!withoutPayload)
          ['payload', payload ?? sha256.convert(utf8.encode(body)).toString()],
        ...?tagsExtra,
      ];
      final auth = Event.create(
        who ?? admin,
        kind: 27235,
        content: content,
        tags: tags,
        createdAt: createdAt,
      );
      final json = auth.toJson();
      if (breakSignature) json['sig'] = '00' * 64;
      final client = HttpClient();
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:${t.port}$path'),
      );
      req.headers.contentType = ContentType('application', 'nostr+json+rpc');
      req.headers.set(
        'authorization',
        'Nostr ${base64Encode(utf8.encode(jsonEncode(json)))}',
      );
      req.write(body);
      final resp = await req.close();
      await resp.drain<void>();
      client.close();
      return resp.statusCode;
    }

    // Valid: u as relay ws URL (as NIP-86 clients sign),
    // exact http u, and with query tied to the request.
    expect(await rpc(), 200);
    expect(await rpc(u: 'http://127.0.0.1:${t.port}/'), 200);
    expect(await rpc(path: '/?x=1'), 200);

    // Invalid: all 401, none executes the RPC.
    final invalid = <String, Future<int> Function()>{
      'vencido (61 s)': () => rpc(createdAt: now() - 61),
      'futuro (61 s)': () => rpc(createdAt: now() + 61),
      'método GET': () => rpc(method: 'GET'),
      'método minúscula': () => rpc(method: 'post'),
      'otra URL': () => rpc(u: 'ws://127.0.0.1:${t.port}/otro'),
      'query distinta': () =>
          rpc(path: '/?x=1', u: 'ws://127.0.0.1:${t.port}/'),
      'otro puerto': () => rpc(u: 'ws://127.0.0.1:9'),
      'payload de otro cuerpo': () =>
          rpc(payload: sha256.convert(utf8.encode('otro')).toString()),
      'payload en mayúsculas': () => rpc(
        payload: sha256
            .convert(utf8.encode('{"method":"supportedmethods","params":[]}'))
            .toString()
            .toUpperCase(),
      ),
      'sin payload': () => rpc(withoutPayload: true),
      'content no vacío': () => rpc(content: 'hola'),
      'u duplicado': () => rpc(
        tagsExtra: [
          ['u', 'ws://127.0.0.1:${t.port}'],
        ],
      ),
      'method duplicado': () => rpc(
        tagsExtra: [
          ['method', 'POST'],
        ],
      ),
      'payload duplicado': () => rpc(
        tagsExtra: [
          [
            'payload',
            sha256
                .convert(
                  utf8.encode('{"method":"supportedmethods","params":[]}'),
                )
                .toString(),
          ],
        ],
      ),
      'firma rota': () => rpc(breakSignature: true),
      'no admin': () => rpc(who: NostrKeys.generate()),
    };
    for (final input in invalid.entries) {
      expect(await input.value(), 401, reason: input.key);
    }

    // The 27235 is neither published over WS nor broadcast to subscribers.
    final spy = await t.connect();
    spy.send([
      'REQ',
      'espia',
      {
        'kinds': [27235],
      },
    ]);
    expect((await spy.next())[0], 'EOSE');
    final token = Event.create(
      admin,
      kind: 27235,
      content: '',
      tags: [
        ['u', 'ws://127.0.0.1:${t.port}'],
        ['method', 'POST'],
        ['payload', sha256.convert(utf8.encode('x')).toString()],
      ],
    );
    final ok = await publish(cli, token);
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('NIP-98'));
    // Nothing broadcast: the spy next message is the EOSE of
    // a new REQ, not a 27235 EVENT.
    spy.send([
      'REQ',
      'espia2',
      {
        'kinds': [1],
      },
    ]);
    expect((await spy.next())[0], 'EOSE');

    final info = await t.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(98));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
    await t.close();
  });
}
