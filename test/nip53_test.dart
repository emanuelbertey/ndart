/// Test NIP-53 actividades en vivo por WebSocket: Ana
/// publica un 30311 completo (title/summary/image/t/
/// streaming/starts/status live/conteos/relays/pinned/
/// participantes Host y Speaker con prueba hex128; llega
/// en vivo), lo edita con el mismo `d` (reemplaza, no
/// coexiste) y lo cierra ended con recording; Beto abre
/// espacio 30312 y sala 30313 colgando de él por `a`;
/// Carla chatea 1311 atada por `a` y marca presencia 10312
/// con hand 1, que reemplaza a la anterior. Se consulta
/// por `#a`/`#d`/`#p`/`#t`. Rechazos sin guardar: sin/doble
/// `d`, status roto, ends antes que starts, conteo roto o
/// actual mayor que total, relays vacío/roto/repetido,
/// pinned roto/repetido, participante sin rol/con hint
/// roto/prueba rota/repetido, image/streaming no URL,
/// 1311 sin `a`/con `a` a otro kind/vacío, 10312 sin `a`/
/// hand roto, 30313 con `a` que no es 30312; NIP-11
/// declara 53 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-53: en vivo, espacio/sala, chat, presencia y filtros', () async {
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
    final coordVivo = '30311:${ana.publicKey}:charla-1';

    cLector.enviar([
      'REQ',
      'vivos',
      {
        'kinds': [30311]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) 30311 completo en vivo.
    final vivo = Event.create(ana,
        kind: 30311,
        content: '',
        tags: [
          ['d', 'charla-1'],
          ['title', 'Charla de relay'],
          ['summary', 'Cómo anda ndart'],
          ['image', 'https://example.com/portada.jpg'],
          ['t', 'nostr'],
          ['streaming', 'https://example.com/vivo.m3u8'],
          ['starts', '$ahora'],
          ['status', 'live'],
          ['current_participants', '3'],
          ['total_participants', '10'],
          ['relays', 'wss://relay.example.com', 'ws://127.0.0.1:7777'],
          ['pinned', 'a' * 64],
          ['p', ana.publicKey, '', 'Host'],
          [
            'p',
            beto.publicKey,
            'wss://relay.example.com',
            'Speaker',
            'b' * 128
          ],
          ['p', carla.publicKey, '', 'Participant'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, vivo))[2], isTrue);
    final enVivo = await cLector.siguiente();
    expect(enVivo[0], 'EVENT');
    expect(enVivo[2]['id'], vivo.id);
    print('en vivo 30311: ${enVivo[2]['tags']}');
    cLector.enviar(['CLOSE', 'vivos']);

    // 2) Edición con mismo d: reemplaza; cierre ended.
    final cierre = Event.create(ana,
        kind: 30311,
        content: '',
        tags: [
          ['d', 'charla-1'],
          ['title', 'Charla de relay'],
          ['t', 'nostr'],
          ['recording', 'https://example.com/grabacion.mp4'],
          ['starts', '$ahora'],
          ['ends', '${ahora + 3600}'],
          ['status', 'ended'],
          ['p', ana.publicKey, '', 'Host'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cAna, cierre))[2], isTrue);
    var r = await pedir(cLector, 'q1', {
      'kinds': [30311],
      '#d': ['charla-1']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {cierre.id});
    print('reemplazo por d: solo queda el cierre');

    // 3) Espacio 30312 + sala 30313 colgando por a.
    final espacio = Event.create(beto,
        kind: 30312,
        content: '',
        tags: [
          ['d', 'sala-general'],
          ['room', 'Sala general'],
          ['summary', 'Para charlar'],
          ['status', 'open'],
          ['service', 'https://meet.example.com'],
          ['endpoint', 'wss://meet.example.com/ws'],
          ['relays', 'wss://relay.example.com'],
          ['p', beto.publicKey, '', 'Owner'],
          ['p', ana.publicKey, '', 'Moderator'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cBeto, espacio))[2], isTrue);
    final sala = Event.create(beto,
        kind: 30313,
        content: '',
        tags: [
          ['d', 'mesa-1'],
          [
            'a',
            '30312:${beto.publicKey}:sala-general',
            'wss://relay.example.com',
            'root'
          ],
          ['title', 'Mesa 1'],
          ['status', 'open'],
          ['starts', '${ahora + 20}'],
          ['p', beto.publicKey, '', 'Host'],
          ['p', carla.publicKey, '', 'Speaker'],
        ],
        createdAt: ahora + 21);
    expect((await publicar(cBeto, sala))[2], isTrue);

    // 4) Chat 1311 atado por a + presencia 10312 que reemplaza.
    final chat = Event.create(carla,
        kind: 1311,
        content: '¡Buenas! Llego justo',
        tags: [
          ['a', coordVivo, 'wss://relay.example.com'],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 30);
    expect((await publicar(cCarla, chat))[2], isTrue);
    final presencia1 = Event.create(carla,
        kind: 10312,
        content: '',
        tags: [
          [
            'a',
            '30312:${beto.publicKey}:sala-general',
            'wss://relay.example.com',
            'root'
          ],
          ['hand', '0'],
        ],
        createdAt: ahora + 31);
    expect((await publicar(cCarla, presencia1))[2], isTrue);
    final presencia2 = Event.create(carla,
        kind: 10312,
        content: '',
        tags: [
          ['a', '30312:${beto.publicKey}:sala-general'],
          ['hand', '1'],
          ['muted', '0'],
          ['onstage', '1'],
        ],
        createdAt: ahora + 32);
    expect((await publicar(cCarla, presencia2))[2], isTrue);
    r = await pedir(cLector, 'q2', {
      'kinds': [10312],
      'authors': [carla.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {presencia2.id});
    print('presencia 10312 reemplaza: solo hand=1');

    // 5) Filtros #a/#p/#t.
    r = await pedir(cLector, 'q3', {
      'kinds': [1311],
      '#a': [coordVivo]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {chat.id});
    r = await pedir(cLector, 'q4', {
      'kinds': [30312, 30313],
      '#p': [carla.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {sala.id});
    r = await pedir(cLector, 'q5', {
      'kinds': [30311],
      '#t': ['nostr']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {cierre.id});
    print('filtros #a/#p/#t: OK');

    // 6) Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['d', 'rota'],
          ['title', 'Rota'],
          ['status', 'planned'],
          ['starts', '$ahora'],
          ['p', ana.publicKey, '', 'Host'],
        ];
    List<List<String>> sin(String nombre) => [
          for (final t in base())
            if (t[0] != nombre) t
        ];
    List<List<String>> con(List<String> tag) => [...base(), tag];
    List<List<String>> cambiando(String nombre, List<String> tag) => [
          for (final t in base())
            if (t[0] == nombre) tag else t
        ];

    final invalidos = <(String, int, String, List<List<String>>)>[
      ('sin d', 30311, '', sin('d')),
      ('d doble', 30311, '', con(['d', 'otra'])),
      ('d vacío', 30311, '', cambiando('d', ['d', ''])),
      ('status roto', 30311, '', cambiando('status', ['status', 'abierto'])),
      (
        'status open en 30311',
        30311,
        '',
        cambiando('status', ['status', 'open'])
      ),
      ('ends antes que starts', 30311, '', con(['ends', '${ahora - 10}'])),
      (
        'starts no numérico',
        30311,
        '',
        cambiando('starts', ['starts', 'mañana'])
      ),
      ('conteo roto', 30311, '', con(['current_participants', '-1'])),
      (
        'actual supera total',
        30311,
        '',
        [
          ...con(['current_participants', '11']),
          ['total_participants', '10'],
        ]
      ),
      ('relays vacío', 30311, '', con(['relays'])),
      ('relays roto', 30311, '', con(['relays', 'https://relay.example.com'])),
      (
        'relays repetido',
        30311,
        '',
        con(['relays', 'wss://relay.example.com', 'wss://relay.example.com'])
      ),
      ('pinned roto', 30311, '', con(['pinned', 'xyz'])),
      (
        'pinned repetido',
        30311,
        '',
        [
          ...con(['pinned', 'c' * 64]),
          ['pinned', 'c' * 64],
        ]
      ),
      (
        'participante sin rol',
        30311,
        '',
        con(['p', beto.publicKey, 'wss://relay.example.com'])
      ),
      (
        'participante hint roto',
        30311,
        '',
        con(['p', beto.publicKey, 'https://relay.example.com', 'Speaker'])
      ),
      (
        'participante prueba rota',
        30311,
        '',
        con(['p', beto.publicKey, '', 'Speaker', 'xyz'])
      ),
      (
        'participante repetido',
        30311,
        '',
        con(['p', ana.publicKey, '', 'Speaker'])
      ),
      ('image no URL', 30311, '', con(['image', 'portada.jpg'])),
      ('streaming no URL', 30311, '', con(['streaming', 'vivo'])),
      ('title duplicado', 30311, '', con(['title', 'Otro'])),
      (
        'chat sin a',
        1311,
        'hola',
        [
          ['p', ana.publicKey]
        ]
      ),
      (
        'chat a a otro kind',
        1311,
        'hola',
        [
          ['a', '30023:${ana.publicKey}:articulo']
        ]
      ),
      (
        'chat vacío',
        1311,
        '  ',
        [
          ['a', coordVivo]
        ]
      ),
      (
        'chat a doble',
        1311,
        'hola',
        [
          ['a', coordVivo],
          ['a', coordVivo],
        ]
      ),
      (
        'presencia sin a',
        10312,
        '',
        [
          ['hand', '1']
        ]
      ),
      (
        'presencia hand roto',
        10312,
        '',
        [
          ['a', '30312:${beto.publicKey}:sala-general'],
          ['hand', 'sí'],
        ]
      ),
      (
        'sala a que no es espacio',
        30313,
        '',
        [
          ['d', 'mesa-rota'],
          ['a', coordVivo],
          ['status', 'open'],
        ]
      ),
      (
        'espacio sin d',
        30312,
        '',
        [
          ['room', 'Sin identidad'],
          ['status', 'open'],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-53'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q6', {
      'kinds': [30311, 30312, 30313, 1311, 10312]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {cierre.id, espacio.id, sala.id, chat.id, presencia2.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(53));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
