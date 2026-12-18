/// Test NIP-54 wiki por WebSocket: Ana publica el artículo
/// kind 30818 del ejemplo de la spec (d wiki + title, llega
/// en vivo), lo edita con el mismo `d` y reemplaza, una
/// versión vieja no pisa; Beto escribe su propia versión del
/// mismo tema (coexisten, autores distintos) con fork a la de
/// Ana, Carla difiere con defer y un artículo con `d` no
/// ASCII (ñoño); redirect 30819 btc -> bitcoin y merge 818
/// de Beto hacia el artículo de Ana con e base + e source;
/// se consulta por `#d`/`#a`/`#p`. Normalización de la spec
/// (What's Up?, Hello World, Ñoño, japonés, cirílico) contra
/// `normalizeDTagWiki`. Rechazos sin guardar: artículo sin
/// contenido/d, d duplicado/vacío/sin normalizar (mayúsculas,
/// espacios, puntuación, guiones repetidos o en bordes),
/// title/summary duplicados o vacíos, a/e rotos o repetidos,
/// marcador roto o fork/defer en un solo tag, autorreferencia;
/// redirect sin a/con dos a/a otro kind/a sí mismo; merge sin
/// a/p/source, p que no es el autor destino, source
/// duplicado o igual a la base, marcador e roto; NIP-11
/// declara 54 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/wiki.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-54: normalización del d según la spec', () {
    expect(normalizeDTagWiki('Wiki Article'), 'wiki-article');
    expect(normalizeDTagWiki("What's Up?"), 'whats-up');
    expect(normalizeDTagWiki('  Hello  World  '), 'hello-world');
    expect(normalizeDTagWiki('Article 1'), 'article-1');
    expect(normalizeDTagWiki('ウィキペディア'), 'ウィキペディア');
    expect(normalizeDTagWiki('Ñoño'), 'ñoño');
    expect(normalizeDTagWiki('Москва'), 'москва');
    expect(normalizeDTagWiki('日本語 Article'), '日本語-article');
    print('normalización d NIP-54: OK');
  });

  test('NIP-54: artículo, fork/defer, redirect, merge, filtros', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCarla = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'wiki',
      {
        'kinds': [30818]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    final articulo = Event.create(ana,
        kind: 30818,
        content: 'A wiki is a hypertext publication collaboratively '
            'edited and managed by its own audience.',
        tags: [
          ['d', 'wiki'],
          ['title', 'Wiki'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, articulo))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], articulo.id);
    print('en vivo artículo wiki 30818: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'wiki']);

    // Ana edita su bitcoin; la versión vieja no pisa.
    List<List<String>> tagsBitcoin() => [
          ['d', 'bitcoin'],
          ['title', 'Bitcoin'],
          ['summary', 'Moneda digital descentralizada'],
        ];
    final bitcoinV1 = Event.create(ana,
        kind: 30818,
        content: 'Bitcoin es una [criptomoneda][] inventada por '
            '[Satoshi Nakamoto][].',
        tags: tagsBitcoin(),
        createdAt: ahora + 10);
    expect((await publicar(cAna, bitcoinV1))[2], isTrue);
    final bitcoinV2 = Event.create(ana,
        kind: 30818,
        content: 'Bitcoin es una [criptomoneda][] inventada por '
            '[Satoshi Nakamoto][]. Ver también [proof of work][].',
        tags: tagsBitcoin(),
        createdAt: ahora + 20);
    expect((await publicar(cAna, bitcoinV2))[2], isTrue);
    final vieja = Event.create(ana,
        kind: 30818,
        content: 'Versión vieja que no debe pisar.',
        tags: tagsBitcoin(),
        createdAt: ahora + 15);
    await publicar(cAna, vieja);

    // Beto escribe su bitcoin forkeando la de Ana: coexisten
    // porque el autor es parte de la coordenada.
    final bitcoinBeto = Event.create(beto,
        kind: 30818,
        content: 'Mi versión de Bitcoin, con el límite de bloque.',
        tags: [
          ['d', 'bitcoin'],
          ['title', 'Bitcoin (versión de Beto)'],
          [
            'a',
            '30818:${ana.publicKey}:bitcoin',
            'wss://relay.example.com',
            'fork'
          ],
          ['e', bitcoinV2.id, 'wss://relay.example.com', 'fork'],
        ],
        createdAt: ahora + 30);
    expect((await publicar(cBeto, bitcoinBeto))[2], isTrue);

    // Carla difiere a la versión de Ana y escribe con d no ASCII.
    final bitcoinCarla = Event.create(carla,
        kind: 30818,
        content: 'La versión de Ana es mejor que la mía.',
        tags: [
          ['d', 'bitcoin'],
          ['a', '30818:${ana.publicKey}:bitcoin', '', 'defer'],
          ['e', bitcoinV2.id, '', 'defer'],
        ],
        createdAt: ahora + 40);
    expect((await publicar(cCarla, bitcoinCarla))[2], isTrue);
    final nono = Event.create(carla,
        kind: 30818,
        content: 'Un ñoño es un niño en rioplatense.',
        tags: [
          ['d', 'ñoño'],
          ['title', 'Ñoño'],
        ],
        createdAt: ahora + 41);
    expect((await publicar(cCarla, nono))[2], isTrue);

    // Redirect btc -> bitcoin de Ana.
    final redirect = Event.create(beto,
        kind: 30819,
        content: '',
        tags: [
          ['d', 'btc'],
          ['a', '30818:${ana.publicKey}:bitcoin', 'wss://relay.example.com'],
        ],
        createdAt: ahora + 50);
    expect((await publicar(cBeto, redirect))[2], isTrue);

    // Merge: Beto pide mergear su fork en el bitcoin de Ana.
    final merge = Event.create(beto,
        kind: 818,
        content: 'I added information about the block size limit',
        tags: [
          ['a', '30818:${ana.publicKey}:bitcoin', 'wss://relay.example.com'],
          ['e', bitcoinV2.id, 'wss://relay.example.com'],
          ['p', ana.publicKey],
          ['e', bitcoinBeto.id, 'wss://relay.example.com', 'source'],
        ],
        createdAt: ahora + 60);
    expect((await publicar(cBeto, merge))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [30818],
      '#d': ['bitcoin']
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {bitcoinV2.id, bitcoinBeto.id, bitcoinCarla.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [30818],
      '#d': ['ñoño']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {nono.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [30819],
      '#d': ['btc']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {redirect.id});
    r = await pedir(cLector, 'q4', {
      'kinds': [818],
      '#p': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {merge.id});
    r = await pedir(cLector, 'q5', {
      'kinds': [818],
      '#a': ['30818:${ana.publicKey}:bitcoin']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {merge.id});
    print('filtros #d/#p/#a, fork/defer, redirect y merge: OK');

    // Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['d', 'tema-roto'],
          ['title', 'Tema'],
        ];
    List<List<String>> con(List<String> tag) => [...base(), tag];
    List<List<String>> reemplazando(String nombre, List<String> tag) => [
          for (final t in base())
            if (t[0] == nombre) tag else t
        ];

    final invalidos = <(String, int, String, List<List<String>>)>[
      ('artículo sin contenido', 30818, '', base()),
      (
        'artículo sin d',
        30818,
        'texto',
        [
          ['title', 'Tema']
        ]
      ),
      ('d duplicado', 30818, 'texto', con(['d', 'otro'])),
      ('d vacío', 30818, 'texto', reemplazando('d', ['d', ''])),
      ('d con mayúsculas', 30818, 'texto', reemplazando('d', ['d', 'Bitcoin'])),
      (
        'd con espacios',
        30818,
        'texto',
        reemplazando('d', ['d', 'proof of work'])
      ),
      (
        'd con puntuación',
        30818,
        'texto',
        reemplazando('d', ['d', "what's-up?"])
      ),
      (
        'd con guiones repetidos',
        30818,
        'texto',
        reemplazando('d', ['d', 'proof--of-work'])
      ),
      (
        'd con guion en borde',
        30818,
        'texto',
        reemplazando('d', ['d', '-bitcoin-'])
      ),
      ('title duplicado', 30818, 'texto', con(['title', 'Otro'])),
      ('summary vacío', 30818, 'texto', con(['summary', '  '])),
      (
        'a de otro kind',
        30818,
        'texto',
        con(['a', '30023:${beto.publicKey}:bitcoin'])
      ),
      (
        'a con d sin normalizar',
        30818,
        'texto',
        con(['a', '30818:${beto.publicKey}:Bitcoin'])
      ),
      (
        'a hint roto',
        30818,
        'texto',
        con([
          'a',
          '30818:${beto.publicKey}:bitcoin',
          'https://relay.example.com'
        ])
      ),
      ('e roto', 30818, 'texto', con(['e', 'xyz'])),
      (
        'a repetido',
        30818,
        'texto',
        [
          ...con(['a', '30818:${beto.publicKey}:bitcoin']),
          ['a', '30818:${carla.publicKey}:bitcoin'],
        ]
      ),
      (
        'marcador roto',
        30818,
        'texto',
        [
          ...con(['a', '30818:${beto.publicKey}:bitcoin', '', 'copia']),
          ['e', 'b' * 64, '', 'copia'],
        ]
      ),
      (
        'fork solo en a',
        30818,
        'texto',
        [
          ...con(['a', '30818:${beto.publicKey}:bitcoin', '', 'fork']),
          ['e', 'b' * 64],
        ]
      ),
      (
        'fork sin e',
        30818,
        'texto',
        con(['a', '30818:${beto.publicKey}:bitcoin', '', 'fork'])
      ),
      (
        'autorrefencia',
        30818,
        'texto',
        con(['a', '30818:${ana.publicKey}:tema-roto'])
      ),
      (
        'redirect sin a',
        30819,
        '',
        [
          ['d', 'btc2']
        ]
      ),
      (
        'redirect con dos a',
        30819,
        '',
        [
          ['d', 'btc2'],
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['a', '30818:${beto.publicKey}:bitcoin'],
        ]
      ),
      (
        'redirect a otro kind',
        30819,
        '',
        [
          ['d', 'btc2'],
          ['a', '30023:${ana.publicKey}:bitcoin'],
        ]
      ),
      (
        'redirect a sí mismo',
        30819,
        '',
        [
          ['d', 'bitcoin'],
          ['a', '30818:${ana.publicKey}:bitcoin'],
        ]
      ),
      (
        'redirect d sin normalizar',
        30819,
        '',
        [
          ['d', 'BTC'],
          ['a', '30818:${ana.publicKey}:bitcoin'],
        ]
      ),
      (
        'merge sin a',
        818,
        'merge',
        [
          ['p', ana.publicKey],
          ['e', 'b' * 64, '', 'source'],
        ]
      ),
      (
        'merge sin p',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['e', 'b' * 64, '', 'source'],
        ]
      ),
      (
        'merge p no es el destino',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', carla.publicKey],
          ['e', 'b' * 64, '', 'source'],
        ]
      ),
      (
        'merge sin source',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', ana.publicKey],
          ['e', 'b' * 64],
        ]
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
        ]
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
        ]
      ),
      (
        'merge marcador e roto',
        818,
        'merge',
        [
          ['a', '30818:${ana.publicKey}:bitcoin'],
          ['p', ana.publicKey],
          ['e', 'b' * 64, '', 'fork'],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-54'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q6', {
      'kinds': [30818, 30819, 818]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      articulo.id,
      bitcoinV2.id,
      bitcoinBeto.id,
      bitcoinCarla.id,
      nono.id,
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
