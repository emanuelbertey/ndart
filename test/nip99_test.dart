/// NIP-99 classifieds test over WebSocket: Ana publishes a
/// complete kind 30402 from the spec example (d, title,
/// summary, published_at, t, image with dimension, location,
/// price USD, status active, g, e/a references; arrives
/// live), edits it to sold with the same `d` and replaces, an
/// old version does not clobber, Beto publishes a minimal one with
/// recurring price in btc and an incomplete 30403 draft;
/// queried by `#d`/`#t`/`#g`. Rejections without storing: without
/// description/title/d, duplicate/empty d, duplicate or empty
/// title/summary/location, broken/future/duplicate
/// published_at, duplicate/short price/non-numeric amount/
/// broken currency/frequency with spaces, broken/duplicate
/// status, broken image/broken/repeated dimension, broken/
/// repeated g, broken or repeated e/a; NIP-11 declares 99
/// (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-99: complete classified, sold replaces, filters', () async {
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
      'avisos',
      {
        'kinds': [30402]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    List<List<String>> tagsAna(String status) => [
          ['d', 'bici-rodado-29'],
          ['title', 'Bicicleta rodado 29'],
          ['summary', 'Poco uso, service al día'],
          ['published_at', '${now - 3600}'],
          ['t', 'bicicletas'],
          ['image', 'https://example.com/bici.jpg', '256x256'],
          ['image', 'https://example.com/bici-2.jpg'],
          ['location', 'Montevideo'],
          ['price', '100', 'USD'],
          ['status', status],
          ['g', '6gydj'],
          ['e', 'b' * 64, 'wss://relay.example.com'],
          [
            'a',
            '30023:${beto.publicKey}:guia-bicis',
            'wss://relay.example.com'
          ],
        ];

    final complete = Event.create(ana,
        kind: 30402,
        content: 'Vendo **bicicleta** rodado 29, poco uso.',
        tags: tagsAna('active'),
        createdAt: now);
    expect((await publish(cAna, complete))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], complete.id);
    print('live classified 30402: ${live[2]['content']}');
    cReader.send(['CLOSE', 'avisos']);

    // Edit to sold with the same d: replaces in SQLite.
    final sold = Event.create(ana,
        kind: 30402,
        content: 'Vendo **bicicleta** rodado 29. VENDIDA.',
        tags: tagsAna('sold'),
        createdAt: now + 10);
    expect((await publish(cAna, sold))[2], isTrue);

    // Old version (smaller created_at) does not clobber the sold one.
    final old = Event.create(ana,
        kind: 30402,
        content: 'Versión vieja que no debe pisar.',
        tags: tagsAna('active'),
        createdAt: now + 5);
    await publish(cAna, old);

    // Beto: minimal with recurring price in btc (spec
    // lowercase ISO-like currency) and incomplete draft.
    final rental = Event.create(beto,
        kind: 30402,
        content: 'Alquilo cuarto cerca de la rambla.',
        tags: [
          ['d', 'cuarto-rambla'],
          ['title', 'Cuarto en alquiler'],
          ['price', '0.005', 'btc', 'month'],
          ['t', 'alquileres'],
        ],
        createdAt: now + 20);
    expect((await publish(cBeto, rental))[2], isTrue);
    final draft = Event.create(beto,
        kind: 30403,
        content: '',
        tags: [
          ['d', 'aviso-en-preparacion'],
        ],
        createdAt: now + 21);
    expect((await publish(cBeto, draft))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [30402],
      '#d': ['bici-rodado-29']
    });
    expect(r.events.map((e) => e['id']).toSet(), {sold.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [30402],
      '#t': ['bicicletas']
    });
    expect(r.events.map((e) => e['id']).toSet(), {sold.id});
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [30402],
      '#g': ['6gydj']
    });
    expect(r.events.map((e) => e['id']).toSet(), {sold.id});
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [30403]
    });
    expect(r.events.map((e) => e['id']).toSet(), {draft.id});
    print('#d/#t/#g filters and 30403 draft: OK');

    // Rejections: invalid shape is not stored.
    List<List<String>> base() => [
          ['d', 'aviso-roto'],
          ['title', 'Aviso'],
          ['price', '50', 'USD'],
        ];
    List<List<String>> withoutTag(String name) => [
          for (final t in base())
            if (t[0] != name) t
        ];
    List<List<String>> withTag(List<String> tag) => [...base(), tag];
    List<List<String>> replacing(String name, List<String> tag) => [
          for (final t in base())
            if (t[0] == name) tag else t
        ];

    final invalid = <(String, String, List<List<String>>)>[
      ('without description', '', base()),
      ('without title', 'texto', withoutTag('title')),
      ('without d', 'texto', withoutTag('d')),
      ('d duplicado', 'texto', withTag(['d', 'otro'])),
      ('d empty', 'texto', replacing('d', ['d', ''])),
      ('title duplicado', 'texto', withTag(['title', 'Otro'])),
      ('title empty', 'texto', replacing('title', ['title', '  '])),
      (
        'summary duplicado',
        'texto',
        [
          ...withTag(['summary', 'a']),
          ['summary', 'b']
        ]
      ),
      ('location empty', 'texto', withTag(['location', '  '])),
      ('published_at broken', 'texto', withTag(['published_at', 'ayer'])),
      (
        'published_at futuro',
        'texto',
        withTag(['published_at', '${now + 99999}'])
      ),
      (
        'published_at duplicado',
        'texto',
        [
          ...withTag(['published_at', '$now']),
          ['published_at', '$now']
        ]
      ),
      ('price duplicado', 'texto', withTag(['price', '60', 'USD'])),
      ('price without currency', 'texto', replacing('price', ['price', '50'])),
      (
        'price monto no numérico',
        'texto',
        replacing('price', ['price', 'cincuenta', 'USD'])
      ),
      (
        'price monto negativo',
        'texto',
        replacing('price', ['price', '-50', 'USD'])
      ),
      (
        'price moneda rota',
        'texto',
        replacing('price', ['price', '50', 'US'])
      ),
      (
        'price frecuencia con espacios',
        'texto',
        replacing('price', ['price', '50', 'USD', 'por mes'])
      ),
      ('status broken', 'texto', withTag(['status', 'pending'])),
      (
        'status duplicado',
        'texto',
        [
          ...withTag(['status', 'active']),
          ['status', 'sold']
        ]
      ),
      ('image broken', 'texto', withTag(['image', 'ftp://example.com/x.jpg'])),
      (
        'image dimensión rota',
        'texto',
        withTag(['image', 'https://example.com/x.jpg', 'grande'])
      ),
      (
        'image repetida',
        'texto',
        [
          ...withTag(['image', 'https://example.com/x.jpg']),
          ['image', 'https://example.com/x.jpg']
        ]
      ),
      ('g broken', 'texto', withTag(['g', '6GYDJ!'])),
      (
        'g repetido',
        'texto',
        [
          ...withTag(['g', '6gydj']),
          ['g', '6gydj']
        ]
      ),
      ('e broken', 'texto', withTag(['e', 'xyz'])),
      (
        'e hint roto',
        'texto',
        withTag(['e', 'b' * 64, 'https://relay.example.com'])
      ),
      ('a broken', 'texto', withTag(['a', 'sin-coordenada'])),
      (
        'a repetido',
        'texto',
        [
          ...withTag(['a', '30023:${beto.publicKey}:guia']),
          ['a', '30023:${beto.publicKey}:guia']
        ]
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, content, tags) = invalid[i];
      final ev = Event.create(ana,
          kind: 30402,
          content: content,
          tags: tags,
          createdAt: now + 100 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-99'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [30402]
    });
    expect(r.events.map((e) => e['id']).toSet(), {sold.id, rental.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(99));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
