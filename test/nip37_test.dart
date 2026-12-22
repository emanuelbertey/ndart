// NIP-37 test over WebSocket: draft 31234 (d + required k,
// NIP-44 content to own pubkey, empty = deleted, replaces
// by d), checkpoint 1234 (a to own 31234) and private relays
// 10013 (encrypted list, without public tags) only get in and are
// served with the owner authenticated (NIP-42): publishing/asking/
// counting/reconciling without auth = auth-required; another authenticated
// neither sees nor counts foreign stuff, not in broad filters nor
// live. Rejections: without d/k, k=31234, plaintext content,
// foreign checkpoint/without a, 10013 with public relay tag or without
// encrypting. NIP-11 declares 37 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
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
  test('NIP-37: drafts 31234/1234/10013 only for their owner', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cAnon = await rt.connect();

    String encrypt(String text) =>
        encryptForNip44(text, ana.privateKey, ana.publicKey);
    final draftJson = jsonEncode({
      'kind': 30023,
      'created_at': now,
      'tags': [
        ['d', 'mi-articulo'],
        ['title', 'Todavía no'],
      ],
      'content': 'texto sin publicar',
    });
    final draft = Event.create(
      ana,
      kind: 31234,
      content: encrypt(draftJson),
      tags: [
        ['d', 'borrador-1'],
        ['k', '30023'],
        ['expiration', '${now + 90 * 24 * 3600}'],
      ],
      createdAt: now,
    );

    // 1) Without auth it does not get in, is not asked, is not counted, is not
    // reconciled: everything auth-required with challenge.
    var ok = await publish(cAna, draft);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));
    expect(ok[3], contains('NIP-37'));
    print('publish without auth: $ok');

    var r = await reqUntilEose(cAnon, 'q-anon', {
      'kinds': [31234],
    });
    expect(r.events, isEmpty);
    expect(r.eose[0], 'CLOSED');
    expect(r.eose[2], contains('auth-required'));

    final closed = await count(cAnon, 'c-anon', {
      'kinds': [31234, 1234, 10013],
    });
    expect(closed[0], 'CLOSED');
    expect(closed[2], contains('auth-required'));

    cAnon.send([
      'NEG-OPEN',
      'neg-anon',
      {
        'kinds': [31234],
      },
      '61',
    ]);
    var m = await cAnon.next();
    if (m[0] == 'AUTH') m = await cAnon.next();
    expect(m[0], 'NEG-ERR');
    expect(m[2], contains('auth-required'));
    print('NEG-OPEN without auth: $m');

    // 2) Authenticated owner: draft + checkpoint + 10013
    // get in; what is served decrypts to what was encrypted.
    await authenticate(cAna, ana);
    expect((await publish(cAna, draft))[2], isTrue);
    final checkpoint = Event.create(
      ana,
      kind: 1234,
      content: encrypt(draftJson),
      tags: [
        ['a', '31234:${ana.publicKey}:borrador-1'],
        ['k', '30023'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cAna, checkpoint))[2], isTrue);
    final private = Event.create(
      ana,
      kind: 10013,
      content: encrypt(
        jsonEncode([
          ['relay', 'wss://privado.example.com'],
        ]),
      ),
      createdAt: now + 2,
    );
    expect((await publish(cAna, private))[2], isTrue);

    r = await reqUntilEose(cAna, 'q-ana', {
      'kinds': [31234, 1234, 10013],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      draft.id,
      checkpoint.id,
      private.id,
    });
    final served = r.events.firstWhere((e) => e['id'] == draft.id);
    expect(
      decryptFromNip44(
        served['content'] as String,
        ana.privateKey,
        ana.publicKey,
      ),
      draftJson,
    );
    r = await reqUntilEose(cAna, 'q-k', {
      'kinds': [31234],
      '#k': ['30023'],
    });
    expect(r.events.map((e) => e['id']), [draft.id]);
    print('owner sees 31234+1234+10013, decrypts OK, by #k 1');

    // 3) Editing replaces by d; empty content = deleted and
    // also replaces (the signal the other device reads).
    final edited = Event.create(
      ana,
      kind: 31234,
      content: encrypt('{"kind":30023,"content":"v2"}'),
      tags: [
        ['d', 'borrador-1'],
        ['k', '30023'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, edited))[2], isTrue);
    final deleted = Event.create(
      ana,
      kind: 31234,
      content: '',
      tags: [
        ['d', 'borrador-1'],
        ['k', '30023'],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cAna, deleted))[2], isTrue);
    r = await reqUntilEose(cAna, 'q-borrado', {
      'kinds': [31234],
    });
    expect(r.events.map((e) => e['id']), [deleted.id]);
    expect(r.events.single['content'], '');
    print('edit and deletion (empty content) replace by d');

    // 4) Another authenticated: foreign stuff is neither served nor counted
    // for him, not asking by author nor in broad filter.
    await authenticate(cBeto, beto);
    r = await reqUntilEose(cBeto, 'q-beto', {
      'kinds': [31234, 1234, 10013],
      'authors': [ana.publicKey],
    });
    expect(r.events, isEmpty);
    expect(r.eose[0], 'EOSE');
    r = await reqUntilEose(cBeto, 'q-amplio', {
      'authors': [ana.publicKey],
    });
    expect(r.events, isEmpty);
    final account = await count(cBeto, 'c-beto', {
      'kinds': [31234, 1234, 10013],
    });
    expect(account[0], 'COUNT');
    expect(account[2]['count'], 0);
    final accountAna = await count(cAna, 'c-ana', {
      'kinds': [31234, 1234, 10013],
    });
    expect(accountAna[2]['count'], 3);
    print('COUNT beto=0 ana=3');

    // 5) Live neither: Beto subscribed to 31234/1 does not receive
    // Ana new draft, does receive the public note that follows.
    cBeto.send([
      'REQ',
      'vivo',
      {
        'kinds': [31234, 1],
      },
    ]);
    expect((await cBeto.next())[0], 'EOSE');
    final live = Event.create(
      ana,
      kind: 31234,
      content: encrypt('{"kind":1,"content":"secreto"}'),
      tags: [
        ['d', 'borrador-2'],
        ['k', '1'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cAna, live))[2], isTrue);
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

    // 6) Authenticated as another does not publish foreign stuff either.
    final foreign = Event.create(
      ana,
      kind: 31234,
      content: encrypt('{}'),
      tags: [
        ['d', 'robado'],
        ['k', '1'],
      ],
      createdAt: now + 12,
    );
    ok = await publish(cBeto, foreign);
    expect(ok[2], isFalse);
    expect(ok[3], contains('auth-required'));

    // 7) Invalid shape, even authenticated: neither gets in nor is stored.
    final invalid = <(String, int, String, List<List<String>>)>[
      (
        '31234 sin d',
        31234,
        encrypt('{}'),
        [
          ['k', '1'],
        ],
      ),
      (
        '31234 sin k',
        31234,
        encrypt('{}'),
        [
          ['d', 'x'],
        ],
      ),
      (
        '31234 k de sí mismo',
        31234,
        encrypt('{}'),
        [
          ['d', 'x'],
          ['k', '31234'],
        ],
      ),
      (
        '31234 k repetido',
        31234,
        encrypt('{}'),
        [
          ['d', 'x'],
          ['k', '1'],
          ['k', '1'],
        ],
      ),
      (
        '31234 en texto plano',
        31234,
        draftJson,
        [
          ['d', 'x'],
          ['k', '30023'],
        ],
      ),
      ('1234 without a', 1234, encrypt('{}'), []),
      (
        '1234 de borrador ajeno',
        1234,
        encrypt('{}'),
        [
          ['a', '31234:${beto.publicKey}:borrador-1'],
        ],
      ),
      (
        '1234 a otro kind',
        1234,
        encrypt('{}'),
        [
          ['a', '30023:${ana.publicKey}:mi-articulo'],
        ],
      ),
      (
        '1234 en texto plano',
        1234,
        draftJson,
        [
          ['a', '31234:${ana.publicKey}:borrador-1'],
        ],
      ),
      (
        '10013 con relay público',
        10013,
        encrypt('[["relay","wss://privado.example.com"]]'),
        [
          ['relay', 'wss://privado.example.com'],
        ],
      ),
      (
        '10013 en texto plano',
        10013,
        '[["relay","wss://privado.example.com"]]',
        [],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 20 + i,
      );
      ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-37'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // The valid stuff stays: deleted + checkpoint + 10013 + live.
    r = await reqUntilEose(cAna, 'q-final', {
      'kinds': [31234, 1234, 10013],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      deleted.id,
      checkpoint.id,
      private.id,
      live.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(37));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
