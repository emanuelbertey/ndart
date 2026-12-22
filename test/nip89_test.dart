// NIP-89 app handlers test over WebSocket: the app
// publishes its complete kind 31990 card from the spec
// example (k 31337/30023, web nevent/nprofile/
// generic templates with `<bech32>`, ios/android, latest/next to
// 35128 manifests, metadata in content; arrives live),
// another app a minimal card with empty content, Ana
// recommends them with kind 31989 (d=31337, a tag with hint and
// platform, platform alone and hint gap) and publishes
// notes with client tag (complete and name only). Queried
// as the spec mandates (REQ 31989 `#d`, 31990 `#k`),
// the card is edited replacing by author+d, the old
// version does not clobber and the recommendation is removed by publishing
// one without a tags. Rejections without storing: absent/
// duplicate/empty/non-kind/leading-zero/out-of-range d,
// a not pointing to 31990/broken/http hint/broken
// platform/repeated, card without k/broken/repeated k, non-http web/
// without host/broken entity/repeated, ios without scheme, broken or
// duplicate latest/next, non-JSON/non-object content/broken-typed
// field, and broken/duplicate client tag in a note;
// NIP-11 declares 89 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-89: card 31990, recommendation 31989, client tag', () async {
    final rt = await start();
    addTearDown(rt.close);
    final app = NostrKeys.generate();
    final other = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cApp = await rt.connect();
    final cOther = await rt.connect();
    final cAna = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'fichas',
      {
        'kinds': [31990],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    final card = Event.create(
      app,
      kind: 31990,
      content: jsonEncode({
        'name': 'Zapstr',
        'about': 'Música en Nostr',
        'picture': 'https://zapstr.example.com/i.png',
        'website': 'https://zapstr.example.com',
      }),
      tags: [
        ['d', 'zapstr'],
        ['k', '31337'],
        ['k', '30023'],
        ['latest', '35128:${app.publicKey}:sitio', 'wss://relay.example.com'],
        ['next', '35128:${app.publicKey}:sitio-v2'],
        ['web', 'https://zapstr.example.com/a/<bech32>', 'naddr'],
        ['web', 'https://zapstr.example.com/p/<bech32>', 'nprofile'],
        ['web', 'https://zapstr.example.com/e/<bech32>'],
        ['ios', 'zapstr://e/<bech32>'],
        ['android', 'https://zapstr.example.com/e/<bech32>'],
      ],
      createdAt: now,
    );
    expect((await publish(cApp, card))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], card.id);
    print('live card 31990 Zapstr (k 31337/30023)');
    cReader.send(['CLOSE', 'fichas']);

    // Minimal card: empty content = use author kind 0.
    final minimum = Event.create(
      other,
      kind: 31990,
      content: '',
      tags: [
        ['d', 'otra-app'],
        ['k', '31337'],
        ['web', 'https://otra.example.com/<bech32>'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cOther, minimum))[2], isTrue);

    // Ana recommends both for kind 31337.
    final coordApp = '31990:${app.publicKey}:zapstr';
    final coordOther = '31990:${other.publicKey}:otra-app';
    final recommendation = Event.create(
      ana,
      kind: 31989,
      content: '',
      tags: [
        ['d', '31337'],
        ['a', coordApp, 'wss://relay.example.com', 'web'],
        ['a', coordApp, 'ios'],
        ['a', coordOther, '', 'android'],
      ],
      createdAt: now + 20,
    );
    expect((await publish(cAna, recommendation))[2], isTrue);

    // Notes with client tag: complete and name only.
    final note = Event.create(
      ana,
      kind: 1,
      content: 'escuchando un tema',
      tags: [
        ['client', 'Zapstr', coordApp, 'wss://relay.example.com'],
      ],
      createdAt: now + 30,
    );
    expect((await publish(cAna, note))[2], isTrue);
    final noteSimple = Event.create(
      ana,
      kind: 1,
      content: 'desde otra app',
      tags: [
        ['client', 'OtraApp'],
      ],
      createdAt: now + 31,
    );
    expect((await publish(cAna, noteSimple))[2], isTrue);

    // Spec flow queries.
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [31989],
      '#d': ['31337'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {recommendation.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [31990],
      '#k': ['31337'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {card.id, minimum.id});
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [31990],
      '#k': ['30023'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {card.id});
    print('spec REQ 31989 #d and 31990 #k: OK');

    // Card edit: same author+d replaces.
    final cardV2 = Event.create(
      app,
      kind: 31990,
      content: jsonEncode({'name': 'Zapstr 2'}),
      tags: [
        ['d', 'zapstr'],
        ['k', '31337'],
        ['web', 'https://zapstr.example.com/e/<bech32>'],
      ],
      createdAt: now + 40,
    );
    expect((await publish(cApp, cardV2))[2], isTrue);

    // Late old version of the same d: does not clobber the current one.
    final old = Event.create(
      app,
      kind: 31990,
      content: jsonEncode({'name': 'Zapstr vieja'}),
      tags: [
        ['d', 'zapstr'],
        ['k', '31337'],
        ['web', 'https://vieja.example.com/<bech32>'],
      ],
      createdAt: now + 35,
    );
    final okOld = await publish(cApp, old);
    print('old card version: $okOld');
    expect(okOld[3], contains('duplicate'));

    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [31990],
      '#k': ['31337'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {cardV2.id, minimum.id});

    // Removing the recommendation: a newer one without a tags.
    final withdrawal = Event.create(
      ana,
      kind: 31989,
      content: '',
      tags: [
        ['d', '31337'],
      ],
      createdAt: now + 50,
    );
    expect((await publish(cAna, withdrawal))[2], isTrue);
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [31989],
      '#d': ['31337'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {withdrawal.id});
    print('card replaced and recommendation removed: OK');

    // Rejections: invalid shape is not stored.
    final invalid = <(String, int, String, List<List<String>>)>[
      (
        '31989 sin d',
        31989,
        '',
        [
          ['a', coordApp],
        ],
      ),
      (
        '31989 d duplicado',
        31989,
        '',
        [
          ['d', '31337'],
          ['d', '31337'],
          ['a', coordApp],
        ],
      ),
      (
        '31989 d no-kind',
        31989,
        '',
        [
          ['d', 'musica'],
          ['a', coordApp],
        ],
      ),
      (
        '31989 d cero a la izquierda',
        31989,
        '',
        [
          ['d', '031337'],
          ['a', coordApp],
        ],
      ),
      (
        '31989 d fuera de rango',
        31989,
        '',
        [
          ['d', '65536'],
          ['a', coordApp],
        ],
      ),
      (
        '31989 a no apunta a 31990',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', '30023:${app.publicKey}:zapstr'],
        ],
      ),
      (
        '31989 a roto',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', 'sin-coordenada'],
        ],
      ),
      (
        '31989 a con d vacío',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', '31990:${app.publicKey}:'],
        ],
      ),
      (
        '31989 a hint http',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', coordApp, 'https://relay.example.com', 'web'],
        ],
      ),
      (
        '31989 a plataforma rota',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', coordApp, 'wss://relay.example.com', 'Web OS'],
        ],
      ),
      (
        '31989 a repetido misma plataforma',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', coordApp, 'web'],
          ['a', coordApp, 'web'],
        ],
      ),
      (
        '31990 sin d',
        31990,
        '',
        [
          ['k', '31337'],
        ],
      ),
      (
        '31990 d vacío',
        31990,
        '',
        [
          ['d', ''],
          ['k', '31337'],
        ],
      ),
      (
        '31990 sin k',
        31990,
        '',
        [
          ['d', 'sin-k'],
        ],
      ),
      (
        '31990 k roto',
        31990,
        '',
        [
          ['d', 'roto-k'],
          ['k', 'kind-1'],
        ],
      ),
      (
        '31990 k cero a la izquierda',
        31990,
        '',
        [
          ['d', 'roto-k2'],
          ['k', '031337'],
        ],
      ),
      (
        '31990 k fuera de rango',
        31990,
        '',
        [
          ['d', 'roto-k3'],
          ['k', '65536'],
        ],
      ),
      (
        '31990 k repetido',
        31990,
        '',
        [
          ['d', 'roto-k4'],
          ['k', '31337'],
          ['k', '31337'],
        ],
      ),
      (
        '31990 web no-http',
        31990,
        '',
        [
          ['d', 'roto-web'],
          ['k', '1'],
          ['web', 'ftp://example.com/<bech32>'],
        ],
      ),
      (
        '31990 web sin host',
        31990,
        '',
        [
          ['d', 'roto-web2'],
          ['k', '1'],
          ['web', 'https:///e/<bech32>'],
        ],
      ),
      (
        '31990 web entidad rota',
        31990,
        '',
        [
          ['d', 'roto-web3'],
          ['k', '1'],
          ['web', 'https://example.com/<bech32>', 'NEvent'],
        ],
      ),
      (
        '31990 web repetido misma entidad',
        31990,
        '',
        [
          ['d', 'roto-web4'],
          ['k', '1'],
          ['web', 'https://a.example.com/<bech32>', 'nevent'],
          ['web', 'https://b.example.com/<bech32>', 'nevent'],
        ],
      ),
      (
        '31990 ios sin esquema',
        31990,
        '',
        [
          ['d', 'roto-ios'],
          ['k', '1'],
          ['ios', 'zapstr/e/<bech32>'],
        ],
      ),
      (
        '31990 latest no es 35128',
        31990,
        '',
        [
          ['d', 'roto-latest'],
          ['k', '1'],
          ['latest', '31990:${app.publicKey}:sitio'],
        ],
      ),
      (
        '31990 latest hint http',
        31990,
        '',
        [
          ['d', 'roto-latest2'],
          ['k', '1'],
          [
            'latest',
            '35128:${app.publicKey}:sitio',
            'https://relay.example.com',
          ],
        ],
      ),
      (
        '31990 next duplicado',
        31990,
        '',
        [
          ['d', 'roto-next'],
          ['k', '1'],
          ['next', '35128:${app.publicKey}:v2'],
          ['next', '35128:${app.publicKey}:v3'],
        ],
      ),
      (
        '31990 content no-JSON',
        31990,
        'Zapstr',
        [
          ['d', 'roto-content'],
          ['k', '1'],
        ],
      ),
      (
        '31990 content no-objeto',
        31990,
        '["Zapstr"]',
        [
          ['d', 'roto-content2'],
          ['k', '1'],
        ],
      ),
      (
        '31990 content name número',
        31990,
        jsonEncode({'name': 42}),
        [
          ['d', 'roto-content3'],
          ['k', '1'],
        ],
      ),
      (
        '31990 content picture ftp',
        31990,
        jsonEncode({'picture': 'ftp://example.com/i.png'}),
        [
          ['d', 'roto-content4'],
          ['k', '1'],
        ],
      ),
      (
        'client nombre vacío',
        1,
        'nota',
        [
          ['client', '  '],
        ],
      ),
      (
        'client duplicado',
        1,
        'nota',
        [
          ['client', 'Zapstr'],
          ['client', 'OtraApp'],
        ],
      ),
      (
        'client dirección no 31990',
        1,
        'nota',
        [
          ['client', 'Zapstr', '30023:${app.publicKey}:zapstr'],
        ],
      ),
      (
        'client hint http',
        1,
        'nota',
        [
          ['client', 'Zapstr', coordApp, 'https://relay.example.com'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-89'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [31990],
    });
    expect(r.events.map((e) => e['id']).toSet(), {cardV2.id, minimum.id});
    r = await reqUntilEose(cReader, 'q7', {
      'kinds': [31989],
    });
    expect(r.events.map((e) => e['id']).toSet(), {withdrawal.id});
    r = await reqUntilEose(cReader, 'q8', {
      'kinds': [1],
    });
    expect(r.events.map((e) => e['id']).toSet(), {note.id, noteSimple.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(89));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
