/// Test NIP-48 por WebSocket: eventos puenteados con tag
/// `proxy` en cualquier kind (ejemplo activitypub de la
/// spec, atproto, rss con guid, web, protocolo custom y un
/// artículo 30023), en vivo y por REQ; nota sin proxy entra
/// igual (es un evento Nostr común). Rechazos sin guardar:
/// proxy duplicado, forma distinta de 3 elementos,
/// protocolo no token minúscula, e id que no cumple el
/// formato de su protocolo. NIP-11 declara 48 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-48: proxy de eventos puenteados', () async {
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
      'vivo',
      {
        'kinds': [1, 30023]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec: objeto ActivityPub puenteado.
    final ap = Evento.crear(ana,
        kind: 1,
        content: "I'm vegan btw",
        tags: [
          [
            'proxy',
            'https://gleasonator.com/objects/'
                '8f6fac53-4f66-4c6e-ac7d-92e5e78c3e79',
            'activitypub'
          ],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, ap))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], ap.id);
    expect(m[2]['tags'], contains(equals(ap.tags.single)));

    // Los demás protocolos de la tabla, con los ejemplos de
    // la spec, más uno custom (la lista puede extenderse).
    final otros = <(String, List<String>)>[
      (
        'atproto',
        [
          'proxy',
          'at://did:plc:zhbjlbmir5dganqhueg7y4i3/'
              'app.bsky.feed.post/3jt5hlibeol2i',
          'atproto'
        ]
      ),
      (
        'rss',
        [
          'proxy',
          'https://soapbox.pub/rss/feed.xml#'
              'https%3A%2F%2Fsoapbox.pub%2Fblog%2F'
              'mostr-fediverse-nostr-bridge',
          'rss'
        ]
      ),
      ('web', ['proxy', 'https://twitter.com/jack/status/20', 'web']),
      ('custom', ['proxy', '!evento123:ejemplo.org', 'matrix']),
    ];
    final validos = <Evento>[ap];
    for (var i = 0; i < otros.length; i++) {
      final ev = Evento.crear(beto,
          kind: 1,
          content: 'puenteado ${otros[i].$1}',
          tags: [otros[i].$2],
          createdAt: ahora + 1 + i);
      expect((await publicar(cBeto, ev))[2], isTrue, reason: otros[i].$1);
      m = await cLector.siguiente();
      expect(m[2]['id'], ev.id, reason: otros[i].$1);
      validos.add(ev);
    }

    // En otro kind igual: el proxy no es solo de kind 1.
    final articulo = Evento.crear(ana,
        kind: 30023,
        content: 'artículo puenteado',
        tags: [
          ['d', 'puenteado'],
          ['title', 'Puenteado'],
          ['proxy', 'https://ejemplo.org/articulo/1', 'web'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cAna, articulo))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], articulo.id);
    validos.add(articulo);
    cLector.enviar(['CLOSE', 'vivo']);
    print('en vivo: activitypub/atproto/rss/web/custom '
        'y artículo 30023');

    // Sin proxy entra igual: es un evento Nostr común.
    final comun = Evento.crear(beto,
        kind: 1, content: 'nota común', createdAt: ahora + 11);
    expect((await publicar(cBeto, comun))[2], isTrue);
    validos.add(comun);

    var r = await pedir(cLector, 'q1', {
      'kinds': [1, 30023]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        validos.map((e) => e.id).toSet());
    print('REQ kinds 1/30023: ${validos.length} guardados');

    // Forma inválida: no entra ni se guarda.
    final invalidos = <(String, List<List<String>>)>[
      (
        'proxy duplicado',
        [
          ['proxy', 'https://ejemplo.org/1', 'web'],
          ['proxy', 'https://ejemplo.org/2', 'web'],
        ]
      ),
      (
        'sin protocolo',
        [
          ['proxy', 'https://ejemplo.org/1']
        ]
      ),
      (
        'cuarto elemento',
        [
          ['proxy', 'https://ejemplo.org/1', 'web', 'extra']
        ]
      ),
      (
        'protocolo vacío',
        [
          ['proxy', 'https://ejemplo.org/1', '']
        ]
      ),
      (
        'protocolo con mayúscula',
        [
          ['proxy', 'https://ejemplo.org/1', 'ActivityPub']
        ]
      ),
      (
        'activitypub id no URL',
        [
          ['proxy', 'objeto-123', 'activitypub']
        ]
      ),
      (
        'activitypub ftp',
        [
          ['proxy', 'ftp://ejemplo.org/objeto/1', 'activitypub']
        ]
      ),
      (
        'web sin host',
        [
          ['proxy', 'https:///status/20', 'web']
        ]
      ),
      (
        'web con credenciales',
        [
          ['proxy', 'https://user:secreto@ejemplo.org/1', 'web']
        ]
      ),
      (
        'web con espacios',
        [
          ['proxy', 'https://ejemplo.org/con espacio', 'web']
        ]
      ),
      (
        'rss sin fragmento guid',
        [
          ['proxy', 'https://ejemplo.org/feed.xml', 'rss']
        ]
      ),
      (
        'rss fragmento vacío',
        [
          ['proxy', 'https://ejemplo.org/feed.xml#', 'rss']
        ]
      ),
      (
        'atproto no AT URI',
        [
          ['proxy', 'https://bsky.app/profile/x/post/1', 'atproto']
        ]
      ),
      (
        'atproto autoridad mala',
        [
          ['proxy', 'at://sinpuntos/app.bsky.feed.post/1', 'atproto']
        ]
      ),
      (
        'atproto parte vacía',
        [
          ['proxy', 'at://did:plc:abc123//rkey1', 'atproto']
        ]
      ),
      (
        'atproto con query',
        [
          ['proxy', 'at://did:plc:abc123/app.bsky.feed.post/1?x=1', 'atproto']
        ]
      ),
      (
        'custom id vacío',
        [
          ['proxy', '', 'matrix']
        ]
      ),
      (
        'custom id con espacios',
        [
          ['proxy', 'id con espacios', 'matrix']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags) = invalidos[i];
      final ev = Evento.crear(ana,
          kind: 1,
          content: 'puente roto',
          tags: tags,
          createdAt: ahora + 20 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-48'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q2', {
      'kinds': [1, 30023]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        validos.map((e) => e.id).toSet());
    print('guardados solo los ${validos.length} válidos');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(48));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
