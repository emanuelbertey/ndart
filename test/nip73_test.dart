// NIP-73 external content identifiers test over
// WebSocket: kind 1 notes with each spec table type
// (web, isbn, geo, osm, iso3166, isan, doi, #,
// podcast guid/item/publisher, bitcoin tx/address,
// ethereum with chainId tx/address), two `i` of the same type
// with a single `k`, external kind 17 reaction with two podcast
// pairs (NIP-25 example), kind 1111 comment with podcast
// `I`/`K` root and mirror `i`/`k` (NIP-22 example) and
// highlight 9802 with `i` source without `k` (NIP-84).
// `#i`/`#k`/`#I` filters. Rejections without storing: `i` without its `k`, `k`
// not matching or orphan or repeated, repeated `i`, URL
// with fragment or uppercase host, isbn with hyphens, uppercase
// geo or with letter outside the geohash, broken osm type/id,
// lowercase iso3166, isan with version, uppercase
// doi, uppercase hashtag, empty podcast guid, uppercase
// tx, EVM address with checksum, non-http hint,
// type outside the table and `I` root without matching `K`;
// NIP-11 declares 73 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-73: table types, filters and rejections', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'externos',
      {
        'kinds': [1],
        '#k': ['isbn'],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Each table type, with its k.
    final testCases = <(String, String)>[
      ('https://myblog.example.com/post/2012-03-27/hello-world', 'web'),
      ('isbn:9780765382030', 'isbn'),
      ('geo:ezs42e44yx96', 'geo'),
      ('osm:node:240949599', 'osm'),
      ('osm:way:5013364', 'osm'),
      ('osm:relation:62422', 'osm'),
      ('iso3166:VE', 'iso3166'),
      ('iso3166:US-CA', 'iso3166'),
      ('isan:0000-0000-401A-0000-7', 'isan'),
      ('doi:10.1000/xyz123', 'doi'),
      ('#nostr', '#'),
      ('podcast:guid:c90e609a-df1e-596a-bd5e-57bcc8aad6cc', 'podcast:guid'),
      (
        'podcast:item:guid:d98d189b-dc7b-45b1-8720-d4b98690f31f',
        'podcast:item:guid',
      ),
      (
        'podcast:publisher:guid:18bcbf10-6701-4ffb-b255-bc057390d738',
        'podcast:publisher:guid',
      ),
      (
        'bitcoin:tx:a1075db55d416d3ca199f55b6084e2115b9345e16c5cf'
            '302fc80e9d5fbf5d48d',
        'bitcoin:tx',
      ),
      ('bitcoin:address:1HQ3Go3ggs8pFnXuHVHRytPCq5fGG8Hbhx', 'bitcoin:address'),
      (
        'ethereum:1:address:0xd8da6bf26964af9d7eed9e03e53415d37aa96045',
        'ethereum:address',
      ),
      (
        'ethereum:100:tx:0x98f7812be496f97f80e2e98d66358d1fc733cf34'
            '176a8356d171ea7fbbe97ccd',
        'ethereum:tx',
      ),
    ];
    final ids = <String, String>{};
    for (var n = 0; n < testCases.length; n++) {
      final (idExternal, type) = testCases[n];
      final note = Event.create(
        ana,
        kind: 1,
        content: 'sobre $idExternal',
        tags: [
          ['i', idExternal],
          ['k', type],
        ],
        createdAt: now + n,
      );
      expect((await publish(cAna, note))[2], isTrue, reason: idExternal);
      ids[idExternal] = note.id;
    }
    // The isbn one arrived live by #k.
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], ids['isbn:9780765382030']);
    cReader.send(['CLOSE', 'externos']);
    print('${testCases.length} table types live/OK');

    // Two i of the same type share a single k; http hint ok.
    final twoBooks = Event.create(
      beto,
      kind: 1,
      content: 'dos libros',
      tags: [
        ['i', 'isbn:9788401032715', 'https://example.com/libro'],
        ['i', 'isbn:9789500766697'],
        ['k', 'isbn'],
      ],
      createdAt: now + 100,
    );
    expect((await publish(cBeto, twoBooks))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      '#i': ['isbn:9780765382030'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {ids['isbn:9780765382030']});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [1],
      '#k': ['osm'],
    });
    expect(r.events.length, 3);
    print('exact #i and type #k filters: OK');

    // External reaction 17 with two podcast pairs (NIP-25).
    final reaction = Event.create(
      beto,
      kind: 17,
      content: '+',
      tags: [
        ['k', 'podcast:guid'],
        [
          'i',
          'podcast:guid:917393e3-1b1e-5cef-ace4-edaa54e1f810',
          'https://fountain.fm/show/QRT0l2EfrKXNGDlRrmjL',
        ],
        ['k', 'podcast:item:guid'],
        [
          'i',
          'podcast:item:guid:PC20-229',
          'https://fountain.fm/episode/DQqBg5sD3qFGMCZoSuLF',
        ],
      ],
      createdAt: now + 110,
    );
    expect((await publish(cBeto, reaction))[2], isTrue);

    // Comment 1111 external root I/K with mirror i/k (NIP-22).
    const episode = 'podcast:item:guid:d98d189b-dc7b-45b1-8720-d4b98690f31f';
    final comment = Event.create(
      ana,
      kind: 1111,
      content: 'gran episodio',
      tags: [
        ['I', episode, 'https://fountain.fm/episode/z1y9TMQRuqXl2awyrQxg'],
        ['K', 'podcast:item:guid'],
        ['i', episode, 'https://fountain.fm/episode/z1y9TMQRuqXl2awyrQxg'],
        ['k', 'podcast:item:guid'],
      ],
      createdAt: now + 120,
    );
    expect((await publish(cAna, comment))[2], isTrue);
    r = await reqUntilEose(cReader, 'q3', {
      '#I': [episode],
    });
    expect(r.events.map((e) => e['id']).toSet(), {comment.id});
    print('reaction 17 and I/K comment: OK');

    // Highlight 9802: i source without k still gets in (NIP-84).
    final featured = Event.create(
      ana,
      kind: 9802,
      content: 'cita del libro',
      tags: [
        ['i', 'isbn:9780765382030'],
      ],
      createdAt: now + 130,
    );
    expect((await publish(cAna, featured))[2], isTrue);

    // Rejections: invalid shape is not stored.
    final invalid = <(String, List<List<String>>)>[
      (
        'i sin k',
        [
          ['i', 'isbn:9780765382030'],
        ],
      ),
      (
        'k no coincide',
        [
          ['i', 'isbn:9780765382030'],
          ['k', 'web'],
        ],
      ),
      (
        'k huérfano',
        [
          ['k', 'web'],
        ],
      ),
      (
        'k repetido',
        [
          ['i', 'isbn:9780765382030'],
          ['k', 'isbn'],
          ['k', 'isbn'],
        ],
      ),
      (
        'i repetido',
        [
          ['i', 'isbn:9780765382030'],
          ['i', 'isbn:9780765382030'],
          ['k', 'isbn'],
        ],
      ),
      (
        'url con fragmento',
        [
          ['i', 'https://example.com/post#seccion'],
          ['k', 'web'],
        ],
      ),
      (
        'url host mayúscula',
        [
          ['i', 'https://Example.com/post'],
          ['k', 'web'],
        ],
      ),
      (
        'isbn con guiones',
        [
          ['i', 'isbn:978-0-7653-8203-0'],
          ['k', 'isbn'],
        ],
      ),
      (
        'geo mayúscula',
        [
          ['i', 'geo:EZS42'],
          ['k', 'geo'],
        ],
      ),
      (
        'geo letra inválida',
        [
          ['i', 'geo:ezs4a'],
          ['k', 'geo'],
        ],
      ),
      (
        'osm tipo roto',
        [
          ['i', 'osm:area:123'],
          ['k', 'osm'],
        ],
      ),
      (
        'osm id no numérico',
        [
          ['i', 'osm:node:abc'],
          ['k', 'osm'],
        ],
      ),
      (
        'iso3166 minúscula',
        [
          ['i', 'iso3166:ve'],
          ['k', 'iso3166'],
        ],
      ),
      (
        'isan con versión',
        [
          ['i', 'isan:0000-0000-401A-0000-7-0000-0000-1'],
          ['k', 'isan'],
        ],
      ),
      (
        'doi mayúscula',
        [
          ['i', 'doi:10.1000/XYZ123'],
          ['k', 'doi'],
        ],
      ),
      (
        'hashtag mayúscula',
        [
          ['i', '#Nostr'],
          ['k', '#'],
        ],
      ),
      (
        'podcast guid vacío',
        [
          ['i', 'podcast:guid:'],
          ['k', 'podcast:guid'],
        ],
      ),
      (
        'tx mayúscula',
        [
          [
            'i',
            'bitcoin:tx:A1075DB55D416D3CA199F55B6084E2115B9345E16C5CF302FC80E9D5FBF5D48D',
          ],
          ['k', 'bitcoin:tx'],
        ],
      ),
      (
        'dirección EVM checksum',
        [
          [
            'i',
            'ethereum:1:address:0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045',
          ],
          ['k', 'ethereum:address'],
        ],
      ),
      (
        'hint no http',
        [
          ['i', 'isbn:9780765382030', 'wss://relay.example.com'],
          ['k', 'isbn'],
        ],
      ),
      (
        'tipo fuera de tabla',
        [
          ['i', 'github:semisol'],
          ['k', 'github'],
        ],
      ),
      (
        'i con espacios',
        [
          ['i', 'isbn:978 076'],
          ['k', 'isbn'],
        ],
      ),
    ];
    for (var n = 0; n < invalid.length; n++) {
      final (name, tags) = invalid[n];
      final ev = Event.create(
        ana,
        kind: 1,
        content: 'roto $name',
        tags: tags,
        createdAt: now + 200 + n,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-73'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }
    // I root with non-matching K (passes NIP-22, falls in 73).
    final commentBroken = Event.create(
      ana,
      kind: 1111,
      content: 'raíz rota',
      tags: [
        ['I', 'isbn:9780765382030'],
        ['K', 'web'],
        ['i', 'isbn:9780765382030'],
        ['k', 'web'],
      ],
      createdAt: now + 300,
    );
    final okBroken = await publish(cAna, commentBroken);
    expect(okBroken[2], isFalse);
    expect(okBroken[3], contains('NIP-73'));

    r = await reqUntilEose(cReader, 'q4', {
      'authors': [ana.publicKey],
      'kinds': [1],
    });
    expect(
      r.events.length,
      testCases.length,
      reason: 'no rejection was stored',
    );

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(73));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
