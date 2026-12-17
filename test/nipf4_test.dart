/// Test NIP-F4 por WebSocket: el podcast (su propio par de
/// claves) publica metadata 10154 con autores p host/editor
/// y websites, la edita y reemplaza (la vieja no pisa);
/// episodio 54 con dos audios (con y sin media type) en
/// vivo y por REQ; el autor declara authored 10064 y una
/// oyente favoritos 10054 con p+url, consultables por `#p`.
/// Rechazos sin guardar ni pisar el válido: 10154 sin
/// title/image/description, duplicados, image/website no
/// http(s), website/autor repetidos, rol fuera de
/// host/cohost/editor, p no hex64 y content no vacío; 54
/// sin title/audio, audio no http(s)/repetido y media type
/// que no es audio/*; 10064 con url o p repetido/no hex64;
/// 10054 con url rota o ítem repetido. NIP-11 declara F4
/// en extensiones (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-F4: podcast 10154, episodio 54, listas 10064/10054', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final podcast = NostrKeys.generate();
    final autora = NostrKeys.generate();
    final editor = NostrKeys.generate();
    final oyente = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cPodcast = await rt.conectar();
    final cAutora = await rt.conectar();
    final cOyente = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [54, 10154]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    List<List<String>> tagsMeta(String titulo) => [
          ['title', titulo],
          ['image', 'https://example.com/portada.jpg'],
          ['description', 'Charlas de relay y mate.'],
          ['website', 'https://example.com'],
          ['website', 'https://example.org/podcast'],
          ['p', autora.publicKey, 'host'],
          ['p', editor.publicKey, 'editor'],
        ];
    final meta = Event.create(podcast,
        kind: 10154,
        content: '',
        tags: tagsMeta('Relay y Mate'),
        createdAt: ahora);
    expect((await publicar(cPodcast, meta))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], meta.id);

    // Edición: mismo autor+kind reemplaza; la vieja no pisa.
    final meta2 = Event.create(podcast,
        kind: 10154,
        content: '',
        tags: tagsMeta('Relay y Mate II'),
        createdAt: ahora + 10);
    expect((await publicar(cPodcast, meta2))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], meta2.id);
    final metaVieja = Event.create(podcast,
        kind: 10154,
        content: '',
        tags: tagsMeta('Viejo'),
        createdAt: ahora + 5);
    // La vieja no pisa ni se difunde (reemplazable NIP-01).
    expect((await publicar(cPodcast, metaVieja))[2], isTrue);

    final episodio = Event.create(podcast,
        kind: 54,
        content: '# Episodio 1\nNotas del episodio.',
        tags: [
          ['title', 'Episodio 1: el relay'],
          ['image', 'https://example.com/ep1.jpg'],
          ['description', 'Primer episodio.'],
          ['audio', 'https://example.com/ep1.mp3', 'audio/mpeg'],
          ['audio', 'https://example.com/ep1.ogg', 'audio/ogg; codecs=opus'],
          ['t', 'nostr'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cPodcast, episodio))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], episodio.id);
    cLector.enviar(['CLOSE', 'vivo']);

    // La autora se declara autora (cruce que hace el cliente)
    // y la oyente lo marca favorito con p + url.
    final authored = Event.create(autora,
        kind: 10064,
        content: '',
        tags: [
          ['p', podcast.publicKey]
        ],
        createdAt: ahora + 30);
    expect((await publicar(cAutora, authored))[2], isTrue);
    final favoritos = Event.create(oyente,
        kind: 10054,
        content: '',
        tags: [
          ['p', podcast.publicKey],
          ['url', 'https://example.com/feed.xml'],
        ],
        createdAt: ahora + 31);
    expect((await publicar(cOyente, favoritos))[2], isTrue);

    var pedido = await pedir(cLector, 'meta', {
      'kinds': [10154],
      'authors': [podcast.publicKey]
    });
    expect(pedido.eventos.map((e) => e['id']), [meta2.id]);
    pedido = await pedir(cLector, 'eps', {
      'kinds': [54],
      'authors': [podcast.publicKey]
    });
    expect(pedido.eventos.map((e) => e['id']), [episodio.id]);
    pedido = await pedir(cLector, 'listas', {
      'kinds': [10054, 10064],
      '#p': [podcast.publicKey]
    });
    expect(pedido.eventos.map((e) => e['id']).toSet(),
        {authored.id, favoritos.id});
    print('F4: metadata reemplaza, episodio y listas por #p OK');

    // Rechazos: no se guardan ni pisan la metadata válida.
    final invalidos = <(String, NostrKeys, int, String, List<List<String>>)>[
      (
        '10154 sin title',
        podcast,
        10154,
        '',
        [
          ['image', 'https://example.com/p.jpg'],
          ['description', 'x'],
        ]
      ),
      (
        '10154 title duplicado',
        podcast,
        10154,
        '',
        [
          ...tagsMeta('A'),
          ['title', 'B'],
        ]
      ),
      (
        '10154 image no http',
        podcast,
        10154,
        '',
        [
          ['title', 'A'],
          ['image', 'ftp://example.com/p.jpg'],
          ['description', 'x'],
        ]
      ),
      (
        '10154 website repetido',
        podcast,
        10154,
        '',
        [
          ...tagsMeta('A'),
          ['website', 'https://example.com'],
        ]
      ),
      (
        '10154 rol inválido',
        podcast,
        10154,
        '',
        [
          ['title', 'A'],
          ['image', 'https://example.com/p.jpg'],
          ['description', 'x'],
          ['p', autora.publicKey, 'productor'],
        ]
      ),
      (
        '10154 autor repetido',
        podcast,
        10154,
        '',
        [
          ...tagsMeta('A'),
          ['p', autora.publicKey, 'cohost'],
        ]
      ),
      (
        '10154 p no hex64',
        podcast,
        10154,
        '',
        [
          ['title', 'A'],
          ['image', 'https://example.com/p.jpg'],
          ['description', 'x'],
          ['p', 'abc', 'host'],
        ]
      ),
      ('10154 content no vacío', podcast, 10154, 'hola', tagsMeta('A')),
      (
        '54 sin title',
        podcast,
        54,
        'notas',
        [
          ['audio', 'https://example.com/ep.mp3'],
        ]
      ),
      (
        '54 sin audio',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
        ]
      ),
      (
        '54 audio no http',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
          ['audio', 'ftp://example.com/ep.mp3'],
        ]
      ),
      (
        '54 audio repetido',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
          ['audio', 'https://example.com/ep.mp3', 'audio/mpeg'],
          ['audio', 'https://example.com/ep.mp3'],
        ]
      ),
      (
        '54 media type no audio',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
          ['audio', 'https://example.com/ep.mp3', 'video/mp4'],
        ]
      ),
      (
        '10064 con url',
        autora,
        10064,
        '',
        [
          ['url', 'https://example.com'],
        ]
      ),
      (
        '10064 p repetido',
        autora,
        10064,
        '',
        [
          ['p', podcast.publicKey],
          ['p', podcast.publicKey],
        ]
      ),
      (
        '10064 p no hex64',
        autora,
        10064,
        '',
        [
          ['p', 'xyz'],
        ]
      ),
      (
        '10054 url rota',
        oyente,
        10054,
        '',
        [
          ['url', 'example.com/feed'],
        ]
      ),
      (
        '10054 ítem repetido',
        oyente,
        10054,
        '',
        [
          ['p', podcast.publicKey],
          ['p', podcast.publicKey],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, claves, kind, content, tags) = invalidos[i];
      final ev = Event.create(claves,
          kind: kind, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cPodcast, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-F4'), reason: nombre);
    }
    print('F4: ${invalidos.length} rechazos sin guardar');

    pedido = await pedir(cLector, 'meta2', {
      'kinds': [10154],
      'authors': [podcast.publicKey]
    });
    expect(pedido.eventos.map((e) => e['id']), [meta2.id]);
    pedido = await pedir(cLector, 'eps2', {
      'kinds': [54]
    });
    expect(pedido.eventos.map((e) => e['id']), [episodio.id]);

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('F4'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
