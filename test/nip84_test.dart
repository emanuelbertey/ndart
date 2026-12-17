/// Test NIP-84 destacados por WebSocket: Ana resalta un
/// fragmento de un artículo kind 30023 de Beto (tags `a`+`e`,
/// `p` author/editor con la forma del ejemplo de la spec y
/// `context`, llega en vivo), Carla resalta una URL externa
/// con `r` + `comment` (quote highlight: `r` source, `r` y
/// `p` mention del comentario), Beto resalta un libro por
/// `i` NIP-73 y un audio NIP-94 con content vacío y fuente
/// `e`; un destacado de texto sin fuente entra (la fuente es
/// SHOULD). Se consulta por `#a`/`#e`/`#r`/`#i`/`#p`.
/// Rechazos sin guardar: sin contenido ni fuente, comment sin
/// fuente, context/comment duplicados o vacíos, e/a/i/r/p
/// rotos o repetidos, rol p desconocido o en 3.er elemento,
/// marca r desconocida, dos r source, y en quote highlight
/// p sin rol / r sin marca; mention sin comment tampoco va.
/// NIP-11 declara 84 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-84: destacado, quote highlight, externo, media, filtros', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final editora = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCarla = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'destacados',
      {
        'kinds': [9802]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Artículo de Beto que Ana va a resaltar.
    final articulo = Event.create(beto,
        kind: 30023,
        content: '# Relay\n\nUn relay guarda eventos firmados y los '
            'sirve a quien los pide por filtro.',
        tags: [
          ['d', 'relay'],
          ['title', 'Relay'],
        ],
        createdAt: ahora);
    expect((await publicar(cBeto, articulo))[2], isTrue);

    final destacado = Event.create(ana,
        kind: 9802,
        content: 'guarda eventos firmados',
        tags: [
          ['a', '30023:${beto.publicKey}:relay', 'wss://relay.example.com'],
          ['e', articulo.id, 'wss://relay.example.com', beto.publicKey],
          ['p', beto.publicKey, 'wss://relay.example.com', 'author'],
          ['p', editora.publicKey, 'wss://relay.example.com', 'editor'],
          [
            'context',
            'Un relay guarda eventos firmados y los sirve a quien '
                'los pide por filtro.'
          ],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cAna, destacado))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], destacado.id);
    print('en vivo destacado 9802: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'destacados']);

    // Quote highlight: Carla cita una URL, comenta y menciona
    // a Ana y otra URL; fuente y menciones van marcadas.
    final cita = Event.create(carla,
        kind: 9802,
        content: 'la firma es la identidad',
        tags: [
          ['r', 'https://example.com/firmas', 'source'],
          ['r', 'https://example.com/otra', 'mention'],
          ['p', beto.publicKey, '', 'author'],
          ['p', ana.publicKey, '', 'mention'],
          ['comment', 'Esto que dice Beto, mirá Ana, es la clave.'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cCarla, cita))[2], isTrue);

    // Externo NIP-73: un libro por ISBN, autor sin rol (sin
    // comment no hace falta distinguir) y r en texto libre.
    final libro = Event.create(beto,
        kind: 9802,
        content: 'El Aleph es uno de los puntos del espacio que '
            'contiene todos los puntos.',
        tags: [
          ['i', 'isbn:9789500766697'],
          ['r', 'El Aleph, Jorge Luis Borges (1949)'],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 30);
    expect((await publicar(cBeto, libro))[2], isTrue);

    // Media sin texto: content vacío, la fuente e identifica
    // el audio NIP-94 resaltado.
    final audio = Event.create(beto,
        kind: 1063,
        content: '',
        tags: [
          ['url', 'https://example.com/charla.mp3'],
          ['m', 'audio/mpeg'],
          ['x', 'a' * 64],
          ['ox', 'a' * 64],
        ],
        createdAt: ahora + 40);
    expect((await publicar(cBeto, audio))[2], isTrue);
    final destacadoAudio = Event.create(ana,
        kind: 9802,
        content: '',
        tags: [
          ['e', audio.id],
          ['comment', 'El minuto 12 es imperdible.'],
        ],
        createdAt: ahora + 41);
    expect((await publicar(cAna, destacadoAudio))[2], isTrue);

    // Texto pelado sin fuente: la spec lo pide con SHOULD,
    // no MUST, así que entra.
    final pelado = Event.create(carla,
        kind: 9802,
        content: 'frase suelta que me gustó',
        tags: [],
        createdAt: ahora + 50);
    expect((await publicar(cCarla, pelado))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [9802],
      '#a': ['30023:${beto.publicKey}:relay']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {destacado.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [9802],
      '#e': [articulo.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {destacado.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [9802],
      '#r': ['https://example.com/firmas']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {cita.id});
    r = await pedir(cLector, 'q4', {
      'kinds': [9802],
      '#i': ['isbn:9789500766697']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {libro.id});
    r = await pedir(cLector, 'q5', {
      'kinds': [9802],
      '#p': [editora.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {destacado.id});
    print('filtros #a/#e/#r/#i/#p, quote, externo y media: OK');

    // Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['r', 'https://example.com/fuente'],
        ];
    List<List<String>> con(List<String> tag) => [...base(), tag];

    final invalidos = <(String, String, List<List<String>>)>[
      ('sin contenido ni fuente', '', []),
      (
        'comment sin fuente',
        'frase',
        [
          ['comment', 'miren esto']
        ]
      ),
      (
        'context duplicado',
        'frase',
        [
          ['r', 'https://example.com/fuente'],
          ['context', 'uno'],
          ['context', 'dos'],
        ]
      ),
      (
        'context vacío',
        'frase',
        [
          ['r', 'https://example.com/fuente'],
          ['context', '  '],
        ]
      ),
      (
        'comment duplicado',
        'frase',
        [
          ['r', 'https://example.com/fuente', 'source'],
          ['comment', 'uno'],
          ['comment', 'dos'],
        ]
      ),
      (
        'comment vacío',
        'frase',
        [
          ['r', 'https://example.com/fuente', 'source'],
          ['comment', ''],
        ]
      ),
      ('e roto', 'frase', con(['e', 'xyz'])),
      ('e hint roto', 'frase', con(['e', 'b' * 64, 'https://x.example'])),
      (
        'e repetido',
        'frase',
        [
          ['e', 'b' * 64],
          ['e', 'b' * 64],
        ]
      ),
      ('a roto', 'frase', con(['a', '30023:no-es-pubkey:relay'])),
      ('a kind gigante', 'frase', con(['a', '99999:${beto.publicKey}:x'])),
      ('i sin tipo', 'frase', con(['i', '9789500766697'])),
      ('i con espacios', 'frase', con(['i', 'isbn:978 950'])),
      (
        'r vacío',
        'frase',
        [
          ['r', '  ']
        ]
      ),
      (
        'r marca rota',
        'frase',
        [
          ['r', 'https://example.com/fuente', 'original']
        ]
      ),
      (
        'dos r source',
        'frase',
        [
          ['r', 'https://example.com/una', 'source'],
          ['r', 'https://example.com/otra', 'source'],
          ['comment', 'cita'],
        ]
      ),
      (
        'r repetido',
        'frase',
        [
          ['r', 'https://example.com/fuente'],
          ['r', 'https://example.com/fuente'],
        ]
      ),
      ('p roto', 'frase', con(['p', 'xyz'])),
      ('p hint roto', 'frase', con(['p', beto.publicKey, 'https://x.example'])),
      ('p rol roto', 'frase', con(['p', beto.publicKey, '', 'traductor'])),
      ('p rol en 3.er elemento', 'frase', con(['p', beto.publicKey, 'author'])),
      (
        'p repetido',
        'frase',
        [
          ...con(['p', beto.publicKey, '', 'author']),
          ['p', beto.publicKey, '', 'author'],
        ]
      ),
      (
        'quote p sin rol',
        'frase',
        [
          ['r', 'https://example.com/fuente', 'source'],
          ['p', beto.publicKey],
          ['comment', 'cita'],
        ]
      ),
      (
        'quote r sin marca',
        'frase',
        [
          ['r', 'https://example.com/fuente'],
          ['comment', 'cita'],
        ]
      ),
      (
        'p mention sin comment',
        'frase',
        con(['p', ana.publicKey, '', 'mention'])
      ),
      (
        'r mention sin comment',
        'frase',
        [
          ['r', 'https://example.com/fuente'],
          ['r', 'https://example.com/otra', 'mention'],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: 9802, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-84'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q6', {
      'kinds': [9802]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {destacado.id, cita.id, libro.id, destacadoAudio.id, pelado.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(84));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
