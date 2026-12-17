/// Test NIP-5A por WebSocket: sitios estáticos (nsites).
/// Raíz kind 15128 con el ejemplo de la spec (path/x
/// aggregate/app/server/title/description/source) en vivo,
/// nombrado kind 35128 `blog`, copia con `a`+`A`, snapshot
/// kind 5128 de la raíz y de la copia (con `A`), reemplazo
/// de raíz y de nombrado por autor+`d`, REQ por `#d`, por
/// `#x` agregado y por `#a`. El agregado se recomputa acá
/// desde la spec (líneas `<hash> <ruta>` ordenadas, SHA-256)
/// sin usar el código del relay. Rechazos sin guardar ni
/// pisar el manifiesto válido: `d` en raíz/snapshot, `d`
/// ausente/mayúscula/largo/con `-` final/duplicado en
/// nombrado, sin `path`, ruta relativa/sin extensión/con
/// `..`/repetida, hash corto/en mayúscula, `x` sin marca
/// aggregate/que no coincide/duplicado, snapshot sin `x`/
/// sin `a`/`a` a otro kind, copia solo con `a` o solo con
/// `A`/a sí misma, `server` no http(s)/repetido, `title`
/// duplicado, `source` http pelado, `app` sin relay/con
/// coordenada no direccionable/repetido. NIP-11 declara 5A
/// en extensiones (no 65/66).
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

const hashIndex =
    '186ea5fd14e88fd1ac49351759e7ab906fa94892002b60bf7f5a428f28ca1c99';
const hashAbout =
    'a1b2c3d4e5f6789012345678901234567890abcdef1234567890abcdef123456';
const hashFavicon =
    'fedcba0987654321fedcba0987654321fedcba0987654321fedcba0987654321';

String agregado(List<List<String>> paths) {
  final lineas = [for (final t in paths) '${t[2]} ${t[1]}\n']..sort();
  return sha256.convert(utf8.encode(lineas.join())).toString();
}

void main() {
  test('NIP-5A: manifiestos nsite 15128/35128 y snapshot 5128', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final lector = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCarla = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [15128, 35128, 5128]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Future<Event> enVivo(Event ev, dynamic conn) async {
      expect((await publicar(conn, ev))[2], isTrue,
          reason: 'kind ${ev.kind} ${ev.tags}');
      final m = await lector.siguiente();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    final pathsRaiz = [
      ['path', '/index.html', hashIndex],
      ['path', '/about.html', hashAbout],
      ['path', '/favicon.ico', hashFavicon],
    ];
    final agregadoRaiz = agregado(pathsRaiz);

    // Ejemplo raíz de la spec, con el agregado real.
    final raiz = await enVivo(
        Event.create(ana, kind: 15128, content: '', createdAt: ahora, tags: [
          ...pathsRaiz,
          ['x', agregadoRaiz, 'aggregate'],
          ['app', '31990:${ana.publicKey}:my-app', 'wss://relay.example.com'],
          [
            'app',
            '32267:${ana.publicKey}:com.example.webapp',
            'wss://relay.example.com'
          ],
          ['server', 'https://blossom.example.com'],
          ['title', 'My Nostr Site'],
          ['description', 'A static website hosted on Nostr'],
          ['source', 'https://github.com/example/my-nostr-site'],
        ]),
        cAna);

    // Ejemplo nombrado de la spec.
    final pathsBlog = [
      ['path', '/index.html', hashIndex],
      ['path', '/post.html', hashAbout],
    ];
    final blog = await enVivo(
        Event.create(beto,
            kind: 35128,
            content: '',
            createdAt: ahora + 1,
            tags: [
              ['d', 'blog'],
              ...pathsBlog,
              ['x', agregado(pathsBlog), 'aggregate'],
              ['server', 'https://blossom.example.com'],
              ['title', 'My Blog'],
            ]),
        cBeto);

    // Copia de la raíz de Ana como nombrado de Carla, sin x
    // (es SHOULD) y con source git nostr://.
    final coordRaizAna = '15128:${ana.publicKey}:';
    final copia = await enVivo(
        Event.create(carla,
            kind: 35128,
            content: '',
            createdAt: ahora + 2,
            tags: [
              ['d', 'copia'],
              ['path', '/index.html', hashIndex],
              ['a', coordRaizAna, 'wss://relay.example.com'],
              ['A', coordRaizAna],
              ['source', 'nostr://npub1ejemplo/relay.example.com/sitio'],
            ]),
        cCarla);

    // Snapshot de la raíz: mismos path, mismo x, un a.
    final snapshot = await enVivo(
        Event.create(ana, kind: 5128, content: '', createdAt: ahora + 3, tags: [
          ...pathsRaiz,
          ['x', agregadoRaiz, 'aggregate'],
          ['a', coordRaizAna],
          ['title', 'My Nostr Site'],
        ]),
        cAna);

    // Snapshot de la copia: a a la copia y A al origen.
    final pathsCopia = [
      ['path', '/index.html', hashIndex],
    ];
    final snapshotCopia = await enVivo(
        Event.create(carla,
            kind: 5128,
            content: '',
            createdAt: ahora + 4,
            tags: [
              ...pathsCopia,
              ['x', agregado(pathsCopia), 'aggregate'],
              ['a', '35128:${carla.publicKey}:copia'],
              ['A', coordRaizAna],
            ]),
        cCarla);

    // Edición de la raíz reemplaza (15128 reemplazable) y la
    // del nombrado también (autor+d).
    final pathsRaiz2 = [
      ['path', '/index.html', hashAbout],
    ];
    final raiz2 = await enVivo(
        Event.create(ana,
            kind: 15128,
            content: '',
            createdAt: ahora + 5,
            tags: [
              ...pathsRaiz2,
              ['x', agregado(pathsRaiz2), 'aggregate'],
            ]),
        cAna);
    final blog2 = await enVivo(
        Event.create(beto,
            kind: 35128,
            content: '',
            createdAt: ahora + 6,
            tags: [
              ['d', 'blog'],
              ['path', '/index.html', hashFavicon],
            ]),
        cBeto);
    lector.enviar(['CLOSE', 'vivo']);
    print('  raíz/nombrado/copia/snapshots/ediciones en vivo');

    var r = await pedir(lector, 'raiz', {
      'kinds': [15128],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [raiz2.id]);
    r = await pedir(lector, 'por-d', {
      'kinds': [35128],
      '#d': ['blog']
    });
    expect(r.eventos.map((e) => e['id']), [blog2.id]);
    r = await pedir(lector, 'por-x', {
      '#x': [agregadoRaiz]
    });
    expect(r.eventos.map((e) => e['id']), [snapshot.id],
        reason: 'la raíz v1 ya fue reemplazada, queda el snapshot');
    r = await pedir(lector, 'por-a', {
      '#a': [coordRaizAna]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {copia.id, snapshot.id});
    r = await pedir(lector, 'snapshots', {
      'kinds': [5128]
    });
    expect(
        r.eventos.map((e) => e['id']).toSet(), {snapshot.id, snapshotCopia.id});
    expect(raiz.id, isNot(raiz2.id));
    expect(blog.id, isNot(blog2.id));
    print('  REQ reemplazo, #d, #x agregado, #a, kinds 5128');

    List<List<String>> base() => [
          ['path', '/index.html', hashIndex],
        ];
    final invalidos = <(String, Event)>[];
    var t = ahora + 10;
    void mal(String nombre, int kind, List<List<String>> tags,
        {NostrKeys? autor}) {
      invalidos.add((
        nombre,
        Event.create(autor ?? ana,
            kind: kind, content: '', tags: tags, createdAt: t++)
      ));
    }

    mal('raíz con d', 15128, [
      ['d', 'sitio'],
      ...base()
    ]);
    mal('snapshot con d', 5128, [
      ['d', 'v1'],
      ...base(),
      ['x', agregado(base()), 'aggregate'],
      ['a', coordRaizAna],
    ]);
    mal('nombrado sin d', 35128, base());
    mal('d mayúscula', 35128, [
      ['d', 'Blog'],
      ...base()
    ]);
    mal('d de 14', 35128, [
      ['d', 'abcdefghijklmn'],
      ...base()
    ]);
    mal('d termina en -', 35128, [
      ['d', 'blog-'],
      ...base()
    ]);
    mal('d duplicado', 35128, [
      ['d', 'blog'],
      ['d', 'otro'],
      ...base()
    ]);
    mal('sin path', 15128, [
      ['title', 'Vacío']
    ]);
    mal('path relativo', 15128, [
      ['path', 'index.html', hashIndex]
    ]);
    mal('path sin extensión', 15128, [
      ['path', '/blog/', hashIndex]
    ]);
    mal('path archivo sin extensión', 15128, [
      ['path', '/LICENSE', hashIndex]
    ]);
    mal('path con ..', 15128, [
      ['path', '/../index.html', hashIndex]
    ]);
    mal('path repetido', 15128, [...base(), ...base()]);
    mal('hash corto', 15128, [
      ['path', '/index.html', 'abcd']
    ]);
    mal('hash mayúscula', 15128, [
      ['path', '/index.html', hashIndex.toUpperCase()]
    ]);
    mal('x sin aggregate', 15128, [
      ...base(),
      ['x', agregado(base())]
    ]);
    mal('x no coincide', 15128, [
      ...base(),
      ['x', hashFavicon, 'aggregate']
    ]);
    mal('x duplicado', 15128, [
      ...base(),
      ['x', agregado(base()), 'aggregate'],
      ['x', agregado(base()), 'aggregate'],
    ]);
    mal('snapshot sin x', 5128, [
      ...base(),
      ['a', coordRaizAna]
    ]);
    mal('snapshot sin a', 5128, [
      ...base(),
      ['x', agregado(base()), 'aggregate']
    ]);
    mal('snapshot a a otro kind', 5128, [
      ...base(),
      ['x', agregado(base()), 'aggregate'],
      ['a', '30023:${ana.publicKey}:articulo'],
    ]);
    mal(
        'copia solo a',
        35128,
        [
          ['d', 'copia2'],
          ...base(),
          ['a', coordRaizAna],
        ],
        autor: carla);
    mal(
        'copia solo A',
        35128,
        [
          ['d', 'copia3'],
          ...base(),
          ['A', coordRaizAna],
        ],
        autor: carla);
    mal(
        'copia a sí misma',
        35128,
        [
          ['d', 'copia'],
          ...base(),
          ['a', '35128:${carla.publicKey}:copia'],
          ['A', '35128:${carla.publicKey}:copia'],
        ],
        autor: carla);
    mal('server ftp', 15128, [
      ...base(),
      ['server', 'ftp://blossom.example.com']
    ]);
    mal('server repetido', 15128, [
      ...base(),
      ['server', 'https://blossom.example.com'],
      ['server', 'https://blossom.example.com'],
    ]);
    mal('title duplicado', 15128, [
      ...base(),
      ['title', 'Uno'],
      ['title', 'Dos'],
    ]);
    mal('source http pelado', 15128, [
      ...base(),
      ['source', 'http://github.com/example/sitio']
    ]);
    mal('app sin relay', 15128, [
      ...base(),
      ['app', '31990:${ana.publicKey}:my-app']
    ]);
    mal('app no direccionable', 15128, [
      ...base(),
      ['app', '1:${ana.publicKey}:nota', 'wss://relay.example.com']
    ]);
    mal('app repetido', 15128, [
      ...base(),
      ['app', '31990:${ana.publicKey}:my-app', 'wss://relay.example.com'],
      ['app', '31990:${ana.publicKey}:my-app', 'wss://otro.example.com'],
    ]);

    for (final (nombre, ev) in invalidos) {
      final conn = ev.pubkey == carla.publicKey ? cCarla : cAna;
      final ok = await publicar(conn, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-5A'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    // Nada inválido quedó ni pisó la raíz válida.
    r = await pedir(lector, 'todos', {
      'kinds': [15128, 35128, 5128]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {raiz2.id, blog2.id, copia.id, snapshot.id, snapshotCopia.id});

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('5A'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
