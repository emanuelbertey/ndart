// NIP-54 wiki test over WebSocket: Ana publishes the spec
// example kind 30818 article (d wiki + title, arrives
// live), edits it with the same `d` and replaces, an
// old version does not clobber; Beto writes his own version of the
// same topic (coexist, distinct authors) with fork to Ana one,
// Carla defers with defer and an article with non-ASCII `d`
// (ñoño); redirect 30819 btc -> bitcoin and merge 818
// from Beto to Ana article with e base + e source;
// queried by `#d`/`#a`/`#p`. Spec normalization
// (What's Up?, Hello World, Ñoño, Japanese, Cyrillic) against
// `normalizeDTagWiki`. Rejections without storing: article without
// content/d, duplicate/empty/unnormalized d (uppercase,
// spaces, punctuation, repeated or edge hyphens),
// duplicate or empty title/summary, broken or repeated a/e,
// broken marker or fork/defer in a single tag, self-reference;
// redirect without a/with two a/a to another kind/a to itself; merge without
// a/p/source, p that is not the target author, duplicate
// source or equal to the base, broken e marker; NIP-11
// declares 54 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/wiki.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-54: d normalization per the spec', () {
    expect(normalizeDTagWiki('Wiki Article'), 'wiki-article');
    expect(normalizeDTagWiki("What's Up?"), 'whats-up');
    expect(normalizeDTagWiki('  Hello  World  '), 'hello-world');
    expect(normalizeDTagWiki('Article 1'), 'article-1');
    expect(normalizeDTagWiki('ウィキペディア'), 'ウィキペディア');
    expect(normalizeDTagWiki('Ñoño'), 'ñoño');
    expect(normalizeDTagWiki('Москва'), 'москва');
    expect(normalizeDTagWiki('日本語 Article'), '日本語-article');
    print('NIP-54 d normalization: OK');
  });

  test('NIP-54: article, fork/defer, redirect, merge, filters', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cCarla = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'wiki',
      {
        'kinds': [30818],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    final article = Event.create(
      ana,
      kind: 30818,
      content:
          'A wiki is a hypertext publication collaboratively '
          'edited and managed by its own audience.',
      tags: [
        ['d', 'wiki'],
        ['title', 'Wiki'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, article))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], article.id);
    print('live wiki article 30818: ${live[2]['content']}');
    cReader.send(['CLOSE', 'wiki']);

    // Ana edits her bitcoin; the old version does not clobber.
    List<List<String>> tagsBitcoin() => [
      ['d', 'bitcoin'],
      ['title', 'Bitcoin'],
      ['summary', 'Moneda digital descentralizada'],
    ];
    final bitcoinV1 = Event.create(
      ana,
      kind: 30818,
      content:
          'Bitcoin es una [criptomoneda][] inventada por '
          '[Satoshi Nakamoto][].',
      tags: tagsBitcoin(),
      createdAt: now + 10,
    );
    expect((await publish(cAna, bitcoinV1))[2], isTrue);
    final bitcoinV2 = Event.create(
      ana,
      kind: 30818,
      content:
          'Bitcoin es una [criptomoneda][] inventada por '
          '[Satoshi Nakamoto][]. Ver también [proof of work][].',
      tags: tagsBitcoin(),
      createdAt: now + 20,
    );
    expect((await publish(cAna, bitcoinV2))[2], isTrue);
    final old = Event.create(
      ana,
      kind: 30818,
      content: 'Versión vieja que no debe pisar.',
      tags: tagsBitcoin(),
      createdAt: now + 15,
    );
    await publish(cAna, old);

    // Beto writes his bitcoin forking Ana one: coexist
    // because the author is part of the coordinate.
    final bitcoinBeto = Event.create(
      beto,
      kind: 30818,
      content: 'Mi versión de Bitcoin, con el límite de bloque.',
      tags: [
        ['d', 'bitcoin'],
        ['title', 'Bitcoin (versión de Beto)'],
        [
          'a',
          '30818:${ana.publicKey}:bitcoin',
          'wss://relay.example.com',
          'fork',
        ],
        ['e', bitcoinV2.id, 'wss://relay.example.com', 'fork'],
      ],
      createdAt: now + 30,
    );
    expect((await publish(cBeto, bitcoinBeto))[2], isTrue);

    // Carla defers to Ana version and writes with non-ASCII d.
    final bitcoinCarla = Event.create(
      carla,
      kind: 30818,
      content: 'La versión de Ana es mejor que la mía.',
      tags: [
        ['d', 'bitcoin'],
        ['a', '30818:${ana.publicKey}:bitcoin', '', 'defer'],
        ['e', bitcoinV2.id, '', 'defer'],
      ],
      createdAt: now + 40,
    );
    expect((await publish(cCarla, bitcoinCarla))[2], isTrue);
    final unicodeArticle = Event.create(
      carla,
      kind: 30818,
      content: 'Un ñoño es un niño en rioplatense.',
      tags: [
        ['d', 'ñoño'],
        ['title', 'Ñoño'],
      ],
      createdAt: now + 41,
    );
    expect((await publish(cCarla, unicodeArticle))[2], isTrue);

    // Redirect btc -> Ana bitcoin.
    final redirect = Event.create(
      beto,
      kind: 30819,
      content: '',
      tags: [
        ['d', 'btc'],
        ['a', '30818:${ana.publicKey}:bitcoin', 'wss://relay.example.com'],
      ],
      createdAt: now + 50,
    );
    expect((await publish(cBeto, redirect))[2], isTrue);

    // Merge: Beto asks to merge his fork into Ana bitcoin.
    final merge = Event.create(
      beto,
      kind: 818,
      content: 'I added information about the block size limit',
      tags: [
        ['a', '30818:${ana.publicKey}:bitcoin', 'wss://relay.example.com'],
        ['e', bitcoinV2.id, 'wss://relay.example.com'],
        ['p', ana.publicKey],
        ['e', bitcoinBeto.id, 'wss://relay.example.com', 'source'],
      ],
      createdAt: now + 60,
    );
    expect((await publish(cBeto, merge))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [30818],
      '#d': ['bitcoin'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      bitcoinV2.id,
      bitcoinBeto.id,
      bitcoinCarla.id,
    });
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [30818],
      '#d': ['ñoño'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {unicodeArticle.id});
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [30819],
      '#d': ['btc'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {redirect.id});
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [818],
      '#p': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {merge.id});
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [818],
      '#a': ['30818:${ana.publicKey}:bitcoin'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {merge.id});
    print('#d/#p/#a filters, fork/defer, redirect and merge: OK');

    // Rejections: invalid shape is not stored.
    List<List<String>> base() => [
      ['d', 'tema-roto'],
      ['title', 'Tema'],
    ];
    List<List<String>> withTag(List<String> tag) => [...base(), tag];
    List<List<String>> replacing(String name, List<String> tag) => [
      for (final t in base())
        if (t[0] == name) tag else t,
    ];

    final invalid = <(String, int, String, List<List<String>>)>[
      ('article without content', 30818, '', base()),
      (
        'artículo sin d',
        30818,
        'texto',
        [
          ['title', 'Tema'],
        ],
      ),
      ('d duplicado', 30818, 'texto', withTag(['d', 'otro'])),
      ('d empty', 30818, 'texto', replacing('d', ['d', ''])),
      ('d with uppercase', 30818, 'texto', replacing('d', ['d', 'Bitcoin'])),
      (
        'd con espacios',
        30818,
        'texto',
        replacing('d', ['d', 'proof of work']),
      ),
      ('d con puntuación', 30818, 'texto', replacing('d', ['d', "what's-up?"])),
      (
        'd con guiones repetidos',
        30818,
        'texto',
        replacing('d', ['d', 'proof--of-work']),
      ),
      (
        'd con guion en borde',
        30818,
        'texto',
        replacing('d', ['d', '-bitcoin-']),
      ),
      ('title duplicado', 30818, 'texto', withTag(['title', 'Otro'])),
      ('summary empty', 30818, 'texto', withTag(['summary', '  '])),
      (
        'a de otro kind',
        30818,
        'texto',
        withTag(['a', '30023:${beto.publicKey}:bitcoin']),
      ),
      (
        'a con d sin normalizar',
        30818,
        'texto',
        withTag(['a', '30818:${beto.publicKey}:Bitcoin']),
      ),
      (
        'a hint roto',
        30818,
        'texto',
        withTag([
          'a',
          '30818:${beto.publicKey}:bitcoin',
          'https://relay.example.com',
        ]),
      ),
      ('e broken', 30818, 'texto', withTag(['e', 'xyz'])),
      (
        'a repetido',
        30818,
        'texto',
        [
          ...withTag(['a', '30818:${beto.publicKey}:bitcoin']),
          ['a', '30818:${carla.publicKey}:bitcoin'],
        ],
      ),
      (
        'marcador roto',
        30818,
        'texto',
        [
          ...withTag(['a', '30818:${beto.publicKey}:bitcoin', '', 'copia']),
          ['e', 'b' * 64, '', 'copia'],
        ],
      ),
      (
        'fork solo en a',
        30818,
        'texto',
        [
          ...withTag(['a', '30818:${beto.publicKey}:bitcoin', '', 'fork']),
          ['e', 'b' * 64],
        ],
      ),
      (
        'fork sin e',
        30818,
        'texto',
        withTag(['a', '30818:${beto.publicKey}:bitcoin', '', 'fork']),
      ),
      (
        'autorrefencia',
        30818,
        'texto',
        withTag(['a', '30818:${ana.publicKey}:tema-roto']),
      ),
      (
        'redirect sin a',
        30819,
        '',
        [
          ['d', 'btc2'],
        ],
      ),
      (
        'redirect con dos a',
        30819,
        '',
        [
          ['d', 'btc2'],
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['a', '30818:${beto.publicKey}:bitcoin'],
        ],
      ),
      (
        'redirect a otro kind',
        30819,
        '',
        [
          ['d', 'btc2'],
          ['a', '30023:${ana.publicKey}:bitcoin'],
        ],
      ),
      (
        'redirect a sí mismo',
        30819,
        '',
        [
          ['d', 'bitcoin'],
          ['a', '30818:${ana.publicKey}:bitcoin'],
        ],
      ),
      (
        'redirect d sin normalizar',
        30819,
        '',
        [
          ['d', 'BTC'],
          ['a', '30818:${ana.publicKey}:bitcoin'],
        ],
      ),
      (
        'merge sin a',
        818,
        'merge',
        [
          ['p', ana.publicKey],
          ['e', 'b' * 64, '', 'source'],
        ],
      ),
      (
        'merge sin p',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['e', 'b' * 64, '', 'source'],
        ],
      ),
      (
        'merge p no es el destino',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', carla.publicKey],
          ['e', 'b' * 64, '', 'source'],
        ],
      ),
      (
        'merge sin source',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', ana.publicKey],
          ['e', 'b' * 64],
        ],
      ),
      (
        'merge source duplicado',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', ana.publicKey],
          ['e', 'b' * 64, '', 'source'],
          ['e', 'c' * 64, '', 'source'],
        ],
      ),
      (
        'merge source igual a base',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', ana.publicKey],
          ['e', 'b' * 64],
          ['e', 'b' * 64, '', 'source'],
        ],
      ),
      (
        'merge marcador e roto',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', ana.publicKey],
          ['e', 'b' * 64, '', 'fork'],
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
      expect(ok[3], contains('NIP-54'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [30818, 30819, 818],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      article.id,
      bitcoinV2.id,
      bitcoinBeto.id,
      bitcoinCarla.id,
      unicodeArticle.id,
      redirect.id,
      merge.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(54));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
