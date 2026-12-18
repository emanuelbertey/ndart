/// Test NIP-10 notas e hilos por WebSocket: raíz kind 1,
/// respuesta directa con `e` marcado root + `p` del autor,
/// respuesta anidada con `e` root/reply y `p` de los involucrados,
/// cita con tag `q`. REQ con ids+#e trae el hilo completo,
/// REQ authors/kinds y `#q` filtran, y la anidada llega en vivo
/// por una suscripción `#e` abierta. NIP-11 declara 10.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-10: hilo kind 1 root/reply, cita q, en vivo', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCarla = await rt.conectar();
    final lector = await rt.conectar();

    // Raíz: kind 1 sin tags e.
    final raiz = Event.create(ana,
        kind: 1, content: 'hilo: mate amargo o dulce?', createdAt: ahora);
    expect((await publicar(cAna, raiz))[2], isTrue);

    // Respuesta directa a la raíz: un solo e marcado root (spec
    // NIP-10) con pubkey del autor referenciado, p de Ana.
    final respuesta = Event.create(beto,
        kind: 1,
        content: 'amargo, obvio',
        tags: [
          ['e', raiz.id, '', 'root', ana.publicKey],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, respuesta))[2], isTrue);

    // Lector se suscribe al hilo por #e: historial + queda viva.
    lector.enviar([
      'REQ',
      'hilo',
      {
        'kinds': [1],
        '#e': [raiz.id]
      }
    ]);
    final historial = <Map<String, dynamic>>[];
    while (true) {
      final m = await lector.siguiente();
      if (m[0] == 'EOSE') break;
      expect(m[0], 'EVENT');
      expect(m[1], 'hilo');
      historial.add((m[2] as Map).cast<String, dynamic>());
    }
    expect(historial.map((e) => e['id']), [respuesta.id]);
    print('historial #e antes de anidar: '
        '${historial.map((e) => e['content']).toList()}');

    // Respuesta anidada de Carla a Beto: e root + e reply, p de
    // Ana y Beto (involucrados del hilo).
    final anidada = Event.create(carla,
        kind: 1,
        content: 'amargo y con yuyos',
        tags: [
          ['e', raiz.id, '', 'root', ana.publicKey],
          ['e', respuesta.id, '', 'reply', beto.publicKey],
          ['p', ana.publicKey],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cCarla, anidada))[2], isTrue);

    // En vivo por la suscripción #e abierta.
    final vivo = await lector.siguiente();
    print('en vivo por #e: ${vivo[0]} ${vivo[1]} ${vivo[2]['content']}');
    expect(vivo[0], 'EVENT');
    expect(vivo[1], 'hilo');
    expect(vivo[2]['id'], anidada.id);
    lector.enviar(['CLOSE', 'hilo']);

    // Cita q: Ana cita la respuesta de Beto, p de Beto.
    final cita = Event.create(ana,
        kind: 1,
        content: 'esto: nostr:nevent1ejemplo',
        tags: [
          ['q', respuesta.id, '', beto.publicKey],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, cita))[2], isTrue);

    // Hilo completo: ids de la raíz OR #e de la raíz (la raíz no
    // lleva tag e; así lo pide un cliente NIP-10).
    lector.enviar([
      'REQ',
      'hilo-completo',
      {
        'ids': [raiz.id]
      },
      {
        'kinds': [1],
        '#e': [raiz.id]
      }
    ]);
    final hilo = <Map<String, dynamic>>[];
    while (true) {
      final m = await lector.siguiente();
      if (m[0] == 'EOSE') break;
      expect(m[0], 'EVENT');
      expect(m[1], 'hilo-completo');
      hilo.add((m[2] as Map).cast<String, dynamic>());
    }
    lector.enviar(['CLOSE', 'hilo-completo']);
    print('hilo completo ids+#e: '
        '${hilo.map((e) => e['content']).toList()}');
    expect(
        hilo.map((e) => e['id']).toSet(), {raiz.id, respuesta.id, anidada.id});

    // Tags preservados tal cual: marcadores root/reply y p.
    final porId = {for (final e in hilo) e['id'] as String: e};
    expect(porId[respuesta.id]!['tags'], [
      ['e', raiz.id, '', 'root', ana.publicKey],
      ['p', ana.publicKey],
    ]);
    expect(porId[anidada.id]!['tags'], [
      ['e', raiz.id, '', 'root', ana.publicKey],
      ['e', respuesta.id, '', 'reply', beto.publicKey],
      ['p', ana.publicKey],
      ['p', beto.publicKey],
    ]);

    // REQ authors/kinds: solo las notas de Beto.
    var r = await pedir(lector, 'q-beto', {
      'authors': [beto.publicKey],
      'kinds': [1]
    });
    expect(r.eventos.map((e) => e['id']), [respuesta.id]);

    // REQ #q: quién citó la respuesta de Beto.
    r = await pedir(lector, 'q-cita', {
      'kinds': [1],
      '#q': [respuesta.id]
    });
    print('cita #q: ${r.eventos.map((e) => e['content']).toList()}');
    expect(r.eventos.map((e) => e['id']), [cita.id]);
    expect(r.eventos.single['tags'], [
      ['q', respuesta.id, '', beto.publicKey],
      ['p', beto.publicKey],
    ]);

    // REQ #p: notas que involucran a Beto (anidada + cita).
    r = await pedir(lector, 'q-p', {
      'kinds': [1],
      '#p': [beto.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {anidada.id, cita.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(10));
  });
}
