/// Test NIP-73 identificadores de contenido externo por
/// WebSocket: notas kind 1 con cada tipo de la tabla de la
/// spec (web, isbn, geo, osm, iso3166, isan, doi, #,
/// podcast guid/item/publisher, bitcoin tx/address,
/// ethereum con chainId tx/address), dos `i` del mismo tipo
/// con un solo `k`, reacción externa kind 17 con dos pares
/// podcast (ejemplo NIP-25), comentario kind 1111 con raíz
/// `I`/`K` podcast e `i`/`k` espejo (ejemplo NIP-22) y
/// destacado 9802 con fuente `i` sin `k` (NIP-84). Filtros
/// `#i`/`#k`/`#I`. Rechazos sin guardar: `i` sin su `k`, `k`
/// que no coincide o huérfano o repetido, `i` repetido, URL
/// con fragmento o host en mayúscula, isbn con guiones, geo
/// en mayúscula o con letra fuera del geohash, osm tipo/id
/// rotos, iso3166 en minúscula, isan con versión, doi en
/// mayúscula, hashtag en mayúscula, podcast guid vacío, tx
/// en mayúscula, dirección EVM con checksum, hint no http,
/// tipo fuera de tabla y raíz `I` sin `K` coincidente;
/// NIP-11 declara 73 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-73: tipos de la tabla, filtros y rechazos', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'externos',
      {
        'kinds': [1],
        '#k': ['isbn']
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Cada tipo de la tabla, con su k.
    final casos = <(String, String)>[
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
        'podcast:item:guid'
      ),
      (
        'podcast:publisher:guid:18bcbf10-6701-4ffb-b255-bc057390d738',
        'podcast:publisher:guid'
      ),
      (
        'bitcoin:tx:a1075db55d416d3ca199f55b6084e2115b9345e16c5cf'
            '302fc80e9d5fbf5d48d',
        'bitcoin:tx'
      ),
      ('bitcoin:address:1HQ3Go3ggs8pFnXuHVHRytPCq5fGG8Hbhx', 'bitcoin:address'),
      (
        'ethereum:1:address:0xd8da6bf26964af9d7eed9e03e53415d37aa96045',
        'ethereum:address'
      ),
      (
        'ethereum:100:tx:0x98f7812be496f97f80e2e98d66358d1fc733cf34'
            '176a8356d171ea7fbbe97ccd',
        'ethereum:tx'
      ),
    ];
    final ids = <String, String>{};
    for (var n = 0; n < casos.length; n++) {
      final (idExterno, tipo) = casos[n];
      final nota = Evento.crear(ana,
          kind: 1,
          content: 'sobre $idExterno',
          tags: [
            ['i', idExterno],
            ['k', tipo]
          ],
          createdAt: ahora + n);
      expect((await publicar(cAna, nota))[2], isTrue, reason: idExterno);
      ids[idExterno] = nota.id;
    }
    // La de isbn llegó en vivo por #k.
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], ids['isbn:9780765382030']);
    cLector.enviar(['CLOSE', 'externos']);
    print('${casos.length} tipos de la tabla en vivo/OK');

    // Dos i del mismo tipo comparten un solo k; hint http ok.
    final dosLibros = Evento.crear(beto,
        kind: 1,
        content: 'dos libros',
        tags: [
          ['i', 'isbn:9788401032715', 'https://example.com/libro'],
          ['i', 'isbn:9789500766697'],
          ['k', 'isbn']
        ],
        createdAt: ahora + 100);
    expect((await publicar(cBeto, dosLibros))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      '#i': ['isbn:9780765382030']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {ids['isbn:9780765382030']});
    r = await pedir(cLector, 'q2', {
      'kinds': [1],
      '#k': ['osm']
    });
    expect(r.eventos.length, 3);
    print('filtros #i exacto y #k de tipo: OK');

    // Reacción externa 17 con dos pares podcast (NIP-25).
    final reaccion = Evento.crear(beto,
        kind: 17,
        content: '+',
        tags: [
          ['k', 'podcast:guid'],
          [
            'i',
            'podcast:guid:917393e3-1b1e-5cef-ace4-edaa54e1f810',
            'https://fountain.fm/show/QRT0l2EfrKXNGDlRrmjL'
          ],
          ['k', 'podcast:item:guid'],
          [
            'i',
            'podcast:item:guid:PC20-229',
            'https://fountain.fm/episode/DQqBg5sD3qFGMCZoSuLF'
          ]
        ],
        createdAt: ahora + 110);
    expect((await publicar(cBeto, reaccion))[2], isTrue);

    // Comentario 1111 raíz externa I/K con espejo i/k (NIP-22).
    const episodio = 'podcast:item:guid:d98d189b-dc7b-45b1-8720-d4b98690f31f';
    final comentario = Evento.crear(ana,
        kind: 1111,
        content: 'gran episodio',
        tags: [
          ['I', episodio, 'https://fountain.fm/episode/z1y9TMQRuqXl2awyrQxg'],
          ['K', 'podcast:item:guid'],
          ['i', episodio, 'https://fountain.fm/episode/z1y9TMQRuqXl2awyrQxg'],
          ['k', 'podcast:item:guid']
        ],
        createdAt: ahora + 120);
    expect((await publicar(cAna, comentario))[2], isTrue);
    r = await pedir(cLector, 'q3', {
      '#I': [episodio]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {comentario.id});
    print('reacción 17 y comentario I/K: OK');

    // Destacado 9802: fuente i sin k sigue entrando (NIP-84).
    final destacado = Evento.crear(ana,
        kind: 9802,
        content: 'cita del libro',
        tags: [
          ['i', 'isbn:9780765382030']
        ],
        createdAt: ahora + 130);
    expect((await publicar(cAna, destacado))[2], isTrue);

    // Rechazos: forma inválida no se guarda.
    final invalidos = <(String, List<List<String>>)>[
      (
        'i sin k',
        [
          ['i', 'isbn:9780765382030']
        ]
      ),
      (
        'k no coincide',
        [
          ['i', 'isbn:9780765382030'],
          ['k', 'web']
        ]
      ),
      (
        'k huérfano',
        [
          ['k', 'web']
        ]
      ),
      (
        'k repetido',
        [
          ['i', 'isbn:9780765382030'],
          ['k', 'isbn'],
          ['k', 'isbn']
        ]
      ),
      (
        'i repetido',
        [
          ['i', 'isbn:9780765382030'],
          ['i', 'isbn:9780765382030'],
          ['k', 'isbn']
        ]
      ),
      (
        'url con fragmento',
        [
          ['i', 'https://example.com/post#seccion'],
          ['k', 'web']
        ]
      ),
      (
        'url host mayúscula',
        [
          ['i', 'https://Example.com/post'],
          ['k', 'web']
        ]
      ),
      (
        'isbn con guiones',
        [
          ['i', 'isbn:978-0-7653-8203-0'],
          ['k', 'isbn']
        ]
      ),
      (
        'geo mayúscula',
        [
          ['i', 'geo:EZS42'],
          ['k', 'geo']
        ]
      ),
      (
        'geo letra inválida',
        [
          ['i', 'geo:ezs4a'],
          ['k', 'geo']
        ]
      ),
      (
        'osm tipo roto',
        [
          ['i', 'osm:area:123'],
          ['k', 'osm']
        ]
      ),
      (
        'osm id no numérico',
        [
          ['i', 'osm:node:abc'],
          ['k', 'osm']
        ]
      ),
      (
        'iso3166 minúscula',
        [
          ['i', 'iso3166:ve'],
          ['k', 'iso3166']
        ]
      ),
      (
        'isan con versión',
        [
          ['i', 'isan:0000-0000-401A-0000-7-0000-0000-1'],
          ['k', 'isan']
        ]
      ),
      (
        'doi mayúscula',
        [
          ['i', 'doi:10.1000/XYZ123'],
          ['k', 'doi']
        ]
      ),
      (
        'hashtag mayúscula',
        [
          ['i', '#Nostr'],
          ['k', '#']
        ]
      ),
      (
        'podcast guid vacío',
        [
          ['i', 'podcast:guid:'],
          ['k', 'podcast:guid']
        ]
      ),
      (
        'tx mayúscula',
        [
          [
            'i',
            'bitcoin:tx:A1075DB55D416D3CA199F55B6084E2115B9345E16C5CF302FC80E9D5FBF5D48D'
          ],
          ['k', 'bitcoin:tx']
        ]
      ),
      (
        'dirección EVM checksum',
        [
          [
            'i',
            'ethereum:1:address:0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045'
          ],
          ['k', 'ethereum:address']
        ]
      ),
      (
        'hint no http',
        [
          ['i', 'isbn:9780765382030', 'wss://relay.example.com'],
          ['k', 'isbn']
        ]
      ),
      (
        'tipo fuera de tabla',
        [
          ['i', 'github:semisol'],
          ['k', 'github']
        ]
      ),
      (
        'i con espacios',
        [
          ['i', 'isbn:978 076'],
          ['k', 'isbn']
        ]
      ),
    ];
    for (var n = 0; n < invalidos.length; n++) {
      final (nombre, tags) = invalidos[n];
      final ev = Evento.crear(ana,
          kind: 1,
          content: 'roto $nombre',
          tags: tags,
          createdAt: ahora + 200 + n);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-73'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }
    // Raíz I con K que no coincide (pasa NIP-22, cae en 73).
    final comentarioRoto = Evento.crear(ana,
        kind: 1111,
        content: 'raíz rota',
        tags: [
          ['I', 'isbn:9780765382030'],
          ['K', 'web'],
          ['i', 'isbn:9780765382030'],
          ['k', 'web']
        ],
        createdAt: ahora + 300);
    final okRoto = await publicar(cAna, comentarioRoto);
    expect(okRoto[2], isFalse);
    expect(okRoto[3], contains('NIP-73'));

    r = await pedir(cLector, 'q4', {
      'authors': [ana.publica],
      'kinds': [1]
    });
    expect(r.eventos.length, casos.length,
        reason: 'ningún rechazo quedó guardado');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(73));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
