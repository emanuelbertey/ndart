/// Test NIP-28 chat público por WebSocket: Ana crea canal 40
/// (llega en vivo), lo renombra con 41, Beto y Caro escriben 42
/// (raíz y reply con mención p) y se consultan por `#e` del
/// canal; Ana oculta un mensaje 43 y silencia a Caro 44, filtros
/// `#e`/`#p`; rechazos sin guardar (40 sin JSON/name, picture no
/// http, 41 sin e/con dos e, 42 sin content/sin root/dos root/
/// reply=canal/p roto, 43 sin e/reason no string, 44 sin p/dos
/// p); NIP-11 declara 28 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-28: canal 40/41, mensajes 42, ocultar 43, silenciar 44', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final caro = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCaro = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'canales',
      {
        'kinds': [40]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Creación del canal (ejemplo de la spec), en vivo.
    final canal = Event.create(ana,
        kind: 40,
        content: jsonEncode({
          'name': 'Demo Channel',
          'about': 'A test channel.',
          'picture': 'https://placekitten.com/200/200',
        }),
        createdAt: ahora);
    expect((await publicar(cAna, canal))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], canal.id);
    print('en vivo canal: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'canales']);

    // 2) Metadata nueva del mismo canal.
    final metadata = Event.create(ana,
        kind: 41,
        content: jsonEncode({
          'name': 'Demo Channel Renombrado',
          'about': 'A test channel.',
          'picture': '',
        }),
        tags: [
          ['e', canal.id, rt.url],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, metadata))[2], isTrue);

    // 3) Mensajes: raíz de Beto y reply de Caro mencionando a Beto.
    final mensaje = Event.create(beto,
        kind: 42,
        content: '¡Hola canal!',
        tags: [
          ['e', canal.id, rt.url, 'root'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, mensaje))[2], isTrue);
    final respuesta = Event.create(caro,
        kind: 42,
        content: '¡Hola Beto!',
        tags: [
          ['e', canal.id, rt.url, 'root'],
          ['e', mensaje.id, rt.url, 'reply'],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cCaro, respuesta))[2], isTrue);
    var r = await pedir(cLector, 'q1', {
      'kinds': [42],
      '#e': [canal.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {mensaje.id, respuesta.id});
    print('mensajes por #e canal: ${r.eventos.length}');

    // 4) Ocultar el mensaje de Caro y silenciarla.
    final ocultar = Event.create(ana,
        kind: 43,
        content: jsonEncode({'reason': 'spam'}),
        tags: [
          ['e', respuesta.id],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cAna, ocultar))[2], isTrue);
    final silenciar = Event.create(ana,
        kind: 44,
        content: jsonEncode({'reason': 'spam'}),
        tags: [
          ['p', caro.publicKey],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cAna, silenciar))[2], isTrue);
    r = await pedir(cLector, 'q2', {
      'kinds': [43],
      '#e': [respuesta.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {ocultar.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [44],
      '#p': [caro.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {silenciar.id});
    print('ocultar 43 y silenciar 44 consultables');

    // Rechazos: ninguno se guarda.
    final invalidos = <(String, int, String, List<List<String>>)>[
      ('40 sin JSON', 40, 'Demo Channel', []),
      ('40 JSON no objeto', 40, '["Demo"]', []),
      ('40 sin name', 40, '{"about":"x"}', []),
      ('40 name vacío', 40, '{"name":"  "}', []),
      ('40 about no string', 40, '{"name":"x","about":3}', []),
      ('40 picture no http', 40, '{"name":"x","picture":"ftp://a/b"}', []),
      ('41 sin e', 41, '{"name":"x"}', []),
      (
        '41 con dos e',
        41,
        '{"name":"x"}',
        [
          ['e', canal.id],
          ['e', mensaje.id],
        ]
      ),
      (
        '41 e roto',
        41,
        '{"name":"x"}',
        [
          ['e', 'xyz'],
        ]
      ),
      (
        '42 sin content',
        42,
        '',
        [
          ['e', canal.id, rt.url, 'root'],
        ]
      ),
      (
        '42 sin root',
        42,
        'hola',
        [
          ['e', canal.id],
        ]
      ),
      (
        '42 dos root',
        42,
        'hola',
        [
          ['e', canal.id, '', 'root'],
          ['e', mensaje.id, '', 'root'],
        ]
      ),
      (
        '42 reply es el canal',
        42,
        'hola',
        [
          ['e', canal.id, '', 'root'],
          ['e', canal.id, '', 'reply'],
        ]
      ),
      (
        '42 hint no ws',
        42,
        'hola',
        [
          ['e', canal.id, 'https://example.com', 'root'],
        ]
      ),
      (
        '42 p roto',
        42,
        'hola',
        [
          ['e', canal.id, '', 'root'],
          ['p', 'xyz'],
        ]
      ),
      ('43 sin e', 43, '{"reason":"spam"}', []),
      (
        '43 reason no string',
        43,
        '{"reason":3}',
        [
          ['e', mensaje.id],
        ]
      ),
      ('44 sin p', 44, '{"reason":"spam"}', []),
      (
        '44 dos p',
        44,
        '',
        [
          ['p', beto.publicKey],
          ['p', caro.publicKey],
        ]
      ),
      (
        '44 p roto',
        44,
        '',
        [
          ['p', 'xyz'],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-28'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // Lo válido sigue intacto tras los rechazos.
    r = await pedir(cLector, 'q4', {
      'kinds': [40, 41, 42, 43, 44]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      canal.id,
      metadata.id,
      mensaje.id,
      respuesta.id,
      ocultar.id,
      silenciar.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(28));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
