/// Test NIP-A4 por WebSocket: mensajes públicos kind 24.
/// A un destinatario con relay hint y a varios sin hint,
/// en vivo y por REQ `#p` (pantalla de notificaciones),
/// con cita `q` a una nota, con expiración NIP-40 futura
/// y reacción kind 7 con `k=24` (la spec lo exige).
/// Rechazos sin guardar: content vacío/blanco, sin `p`,
/// `p` no hex64 / en mayúscula / repetido, hint que no es
/// ws(s) o con credenciales, tag `p` con elementos de
/// más, y tag `e` (sin hilos). Una nota kind 1 con `e`
/// sigue entrando: la prohibición es solo del 24.
/// NIP-11 declara A4 en extensiones (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-A4: mensajes públicos kind 24', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final lector = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [24, 7, 1]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Future<Event> enVivo(Event ev, dynamic conn) async {
      expect((await publicar(conn, ev))[2], isTrue);
      final m = await lector.siguiente();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Forma de la spec: un destinatario con relay hint.
    final aviso = await enVivo(
        Event.create(ana,
            kind: 24,
            content: 'Beto, te dejé el libro en la puerta.',
            tags: [
              ['p', beto.publicKey, 'wss://relay.example'],
            ],
            createdAt: ahora),
        cAna);

    // Varios destinatarios, sin hint, con expiración
    // recomendada por la spec (NIP-40, futura).
    final grupal = await enVivo(
        Event.create(ana,
            kind: 24,
            content: 'Mañana a las 10 en la plaza.',
            tags: [
              ['p', beto.publicKey],
              ['p', carla.publicKey],
              ['expiration', '${ahora + 86400}'],
            ],
            createdAt: ahora + 1),
        cAna);

    // Cita con q a una nota kind 1 (NIP-18/A4).
    final nota = await enVivo(
        Event.create(beto,
            kind: 1,
            content: 'Publiqué el horario nuevo.',
            tags: [],
            createdAt: ahora + 2),
        cBeto);
    final cita = await enVivo(
        Event.create(ana,
            kind: 24,
            content: 'Carla, mirá esto: nostr:nevent1…',
            tags: [
              ['p', carla.publicKey],
              ['q', nota.id, 'wss://relay.example', beto.publicKey],
            ],
            createdAt: ahora + 3),
        cAna);

    // Reacción al aviso con k=24, como pide la spec.
    final reaccion = await enVivo(
        Event.create(beto,
            kind: 7,
            content: '+',
            tags: [
              ['e', aviso.id],
              ['p', ana.publicKey],
              ['k', '24'],
            ],
            createdAt: ahora + 4),
        cBeto);
    lector.enviar(['CLOSE', 'vivo']);

    // Notificaciones de Beto y de Carla por #p.
    var r = await pedir(lector, 'para-beto', {
      'kinds': [24],
      '#p': [beto.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {aviso.id, grupal.id});
    r = await pedir(lector, 'para-carla', {
      'kinds': [24],
      '#p': [carla.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {grupal.id, cita.id});

    final invalidos = <(String, Event)>[];
    var t = ahora + 10;
    void mal(String nombre, List<List<String>> tags,
        {String content = 'hola'}) {
      invalidos.add((
        nombre,
        Event.create(ana,
            kind: 24, content: content, tags: tags, createdAt: t++)
      ));
    }

    mal(
        'content vacío',
        [
          ['p', beto.publicKey]
        ],
        content: '');
    mal(
        'content blanco',
        [
          ['p', beto.publicKey]
        ],
        content: '   \n ');
    mal('sin p', [
      ['t', 'aviso']
    ]);
    mal('p no hex64', [
      ['p', 'beto']
    ]);
    mal('p en mayúscula', [
      ['p', beto.publicKey.toUpperCase()]
    ]);
    mal('p repetido', [
      ['p', beto.publicKey],
      ['p', beto.publicKey, 'wss://relay.example'],
    ]);
    mal('hint https', [
      ['p', beto.publicKey, 'https://relay.example']
    ]);
    mal('hint con credenciales', [
      ['p', beto.publicKey, 'wss://ana:secreto@relay.example']
    ]);
    mal('p con elementos de más', [
      ['p', beto.publicKey, 'wss://relay.example', 'extra']
    ]);
    mal('tag e (hilo)', [
      ['p', beto.publicKey],
      ['e', nota.id],
    ]);

    for (final (nombre, ev) in invalidos) {
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-A4'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    // La prohibición del e es del 24, no de la nota.
    final respuesta = Event.create(ana,
        kind: 1,
        content: 'Respuesta normal con e.',
        tags: [
          ['e', nota.id, '', 'reply'],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 30);
    expect((await publicar(cAna, respuesta))[2], isTrue);

    // Solo quedaron los 24 válidos.
    r = await pedir(lector, 'todos', {
      'kinds': [24]
    });
    expect(
        r.eventos.map((e) => e['id']).toSet(), {aviso.id, grupal.id, cita.id});
    r = await pedir(lector, 'reacciones', {
      'kinds': [7],
      '#k': ['24']
    });
    expect(r.eventos.map((e) => e['id']), [reaccion.id]);

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('A4'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
