/// Test NIP-18 reposts por WebSocket: kind 6 de una nota kind 1 con
/// JSON embebido (difusión en vivo por `#e`, REQ `#e`/`#p`), kind 6
/// con content vacío, kind 16 genérico de un artículo 30023 con
/// `k`/`a`, quote repost kind 1 con tag `q` (REQ `#q`) y rechazos:
/// sin `e`, `e` roto, URL de relay trucha, embebido que no es el del
/// tag `e`, kind 6 embebiendo no-kind-1, kind 16 de kind 1, kind 16
/// de reemplazable sin `a` ni JSON, `q` roto. Lo rechazado no se
/// guarda. NIP-11 declara 18.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-18: reposts kind 6/16 y quote q', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final lector = await rt.conectar();

    final nota = Event.create(ana,
        kind: 1, content: 'nota para repostear', createdAt: ahora);
    expect((await publicar(cAna, nota))[2], isTrue);

    // Lector suscrito a reposts de la nota: queda vivo.
    lector.enviar([
      'REQ',
      'reposts',
      {
        'kinds': [6, 16],
        '#e': [nota.id]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    // Kind 6 con JSON embebido y URL de relay en el tag e.
    final repost = Event.create(beto,
        kind: 6,
        content: jsonEncode(nota.toJson()),
        tags: [
          ['e', nota.id, rt.url],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, repost))[2], isTrue);
    final vivo = await lector.siguiente();
    print('en vivo #e: kind ${vivo[2]['kind']} de ${vivo[2]['pubkey']}');
    expect(vivo[2]['id'], repost.id);
    lector.enviar(['CLOSE', 'reposts']);

    // Kind 6 con content vacío también vale (spec: MAY be empty).
    final repostVacio = Event.create(beto,
        kind: 6,
        content: '',
        tags: [
          ['e', nota.id, rt.url],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, repostVacio))[2], isTrue);

    // REQ #e trae ambos reposts; #p por autora original también.
    var r = await pedir(lector, 'q-e', {
      'kinds': [6],
      '#e': [nota.id]
    });
    expect(r.eventos.map((e) => e['id']),
        containsAll([repost.id, repostVacio.id]));
    r = await pedir(lector, 'q-p', {
      'kinds': [6],
      '#p': [ana.publicKey]
    });
    expect(r.eventos, hasLength(2));

    // Kind 16 genérico: artículo 30023 con k + a + JSON embebido.
    final articulo = Event.create(ana,
        kind: 30023,
        content: '# Mate',
        tags: [
          ['d', 'mate'],
          ['title', 'Mate'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, articulo))[2], isTrue);
    final coord = '30023:${ana.publicKey}:mate';
    final generico = Event.create(beto,
        kind: 16,
        content: jsonEncode(articulo.toJson()),
        tags: [
          ['e', articulo.id, rt.url],
          ['p', ana.publicKey],
          ['k', '30023'],
          ['a', coord],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cBeto, generico))[2], isTrue);
    r = await pedir(lector, 'q-a', {
      'kinds': [16],
      '#a': [coord]
    });
    expect(r.eventos.map((e) => e['id']), [generico.id]);
    r = await pedir(lector, 'q-k', {
      'kinds': [16],
      '#k': ['30023']
    });
    expect(r.eventos.map((e) => e['id']), [generico.id]);

    // Quote repost: kind 1 con q a la nota, REQ #q lo trae.
    final cita = Event.create(beto,
        kind: 1,
        content: 'esto, tal cual',
        tags: [
          ['q', nota.id, rt.url, ana.publicKey],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cBeto, cita))[2], isTrue);
    r = await pedir(lector, 'q-q', {
      'kinds': [1],
      '#q': [nota.id]
    });
    expect(r.eventos.map((e) => e['id']), [cita.id]);

    // Rechazos: ninguno se guarda (cantidad no cambia).
    final antes = rt.almacen.totalCount;
    Future<void> rechaza(Event e, String pista) async {
      final ok = await publicar(cBeto, e);
      print('rechaza ($pista) -> $ok');
      expect(ok[2], isFalse, reason: '$ok');
      expect(ok[3], contains('NIP-18'), reason: '$ok');
    }

    await rechaza(
        Event.create(beto, kind: 6, content: '', createdAt: ahora + 6),
        'kind 6 sin e');
    await rechaza(
        Event.create(beto,
            kind: 6,
            content: '',
            tags: [
              ['e', 'no-es-hex']
            ],
            createdAt: ahora + 7),
        'e roto');
    await rechaza(
        Event.create(beto,
            kind: 6,
            content: '',
            tags: [
              ['e', nota.id, 'https://no-es-relay.test']
            ],
            createdAt: ahora + 8),
        'URL de relay trucha');
    // Embebido distinto del tag e: la nota embebida es otra.
    final otra =
        Event.create(ana, kind: 1, content: 'otra nota', createdAt: ahora + 9);
    await rechaza(
        Event.create(beto,
            kind: 6,
            content: jsonEncode(otra.toJson()),
            tags: [
              ['e', nota.id, rt.url]
            ],
            createdAt: ahora + 10),
        'embebido != tag e');
    // Kind 6 embebiendo un artículo (no kind 1).
    await rechaza(
        Event.create(beto,
            kind: 6,
            content: jsonEncode(articulo.toJson()),
            tags: [
              ['e', articulo.id, rt.url]
            ],
            createdAt: ahora + 11),
        'kind 6 de no-kind-1');
    // Kind 16 reposteando kind 1.
    await rechaza(
        Event.create(beto,
            kind: 16,
            content: jsonEncode(nota.toJson()),
            tags: [
              ['e', nota.id, rt.url],
              ['k', '1'],
            ],
            createdAt: ahora + 12),
        'kind 16 de kind 1');
    // Kind 16 de direccionable sin a y sin JSON embebido.
    await rechaza(
        Event.create(beto,
            kind: 16,
            content: '',
            tags: [
              ['e', articulo.id, rt.url],
              ['k', '30023'],
            ],
            createdAt: ahora + 13),
        'kind 16 reemplazable sin a ni JSON');
    // Content que no es JSON.
    await rechaza(
        Event.create(beto,
            kind: 6,
            content: 'esto no es el JSON',
            tags: [
              ['e', nota.id, rt.url]
            ],
            createdAt: ahora + 14),
        'content no JSON');
    // q roto en una nota común.
    await rechaza(
        Event.create(beto,
            kind: 1,
            content: 'cita rota',
            tags: [
              ['q', 'no-es-hex']
            ],
            createdAt: ahora + 15),
        'q roto');
    expect(rt.almacen.totalCount, antes,
        reason: 'un repost rechazado quedó guardado');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(18));
  });
}
