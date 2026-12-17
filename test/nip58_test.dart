/// Test NIP-58 insignias por WebSocket: definición 30009 de
/// Ana (d/name/description/image/thumb, ejemplo bravery de la
/// spec), edición que reemplaza por autor+d, premio kind 8 a
/// Beto y Carla en vivo por `#p`, perfil 10008 de Beto con par
/// a/e + referencia a set, set 30008 de Beto; filtros `#a`/`#p`/
/// `#d`; rechazos sin guardar (30009 sin d / d duplicado /
/// image no URL / dimensiones rotas / name duplicado, premio
/// sin a / a de otro emisor / a no 30009 / sin p / p roto /
/// p repetido, perfil con a sin e / e huérfano / a no 30009 /
/// par repetido, set con a 30008); NIP-11 declara 58 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-58: definición, premio, perfil y set de insignias', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate(); // emisora
    final beto = NostrKeys.generate(); // premiado, exhibe
    final carla = NostrKeys.generate(); // premiada
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    // El lector escucha premios para Beto en vivo por #p.
    cLector.enviar([
      'REQ',
      'premios',
      {
        'kinds': [8],
        '#p': [beto.publicKey]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Definición bravery (ejemplo de la spec).
    final definicion = Event.create(ana,
        kind: 30009,
        content: '',
        tags: [
          ['d', 'bravery'],
          ['name', 'Medal of Bravery'],
          ['description', 'Awarded to users demonstrating bravery'],
          ['image', 'https://example.com/bravery.png', '1024x1024'],
          ['thumb', 'https://example.com/bravery_256.png', '256x256'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, definicion))[2], isTrue);
    final coord = '30009:${ana.publicKey}:bravery';

    // 2) Premio a Beto y Carla: llega en vivo al lector.
    final premio = Event.create(ana,
        kind: 8,
        content: '',
        tags: [
          ['a', coord],
          ['p', beto.publicKey, 'ws://127.0.0.1'],
          ['p', carla.publicKey],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, premio))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[1], 'premios');
    expect(vivo[2]['id'], premio.id);
    print('en vivo premio kind 8: ${vivo[2]['tags']}');
    cLector.enviar(['CLOSE', 'premios']);

    // 3) Set 30008 de Beto con el par a/e, y perfil 10008 que
    // exhibe el par y además referencia el set entero.
    final set = Event.create(beto,
        kind: 30008,
        content: '',
        tags: [
          ['d', 'logros'],
          ['title', 'Mis logros'],
          ['a', coord],
          ['e', premio.id, 'ws://127.0.0.1'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, set))[2], isTrue);
    final coordSet = '30008:${beto.publicKey}:logros';
    final perfil = Event.create(beto,
        kind: 10008,
        content: '',
        tags: [
          ['a', coord],
          ['e', premio.id, 'ws://127.0.0.1'],
          ['a', coordSet],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cBeto, perfil))[2], isTrue);

    // 4) Edición de la definición: reemplaza por autor+d.
    final edicion = Event.create(ana,
        kind: 30009,
        content: '',
        tags: [
          ['d', 'bravery'],
          ['name', 'Medalla de Valentía'],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cAna, edicion))[2], isTrue);

    // Filtros guardados.
    Future<List<String>> ids(Map<String, dynamic> filtro, String id) async {
      final r = await pedir(cLector, id, filtro);
      return [for (final e in r.eventos) e['id'] as String];
    }

    expect(
        await ids({
          'kinds': [30009],
          'authors': [ana.publicKey]
        }, 'q-def'),
        [edicion.id],
        reason: 'la edición reemplazó a la definición original');
    expect(
        await ids({
          'kinds': [8],
          '#a': [coord]
        }, 'q-premio-a'),
        [premio.id]);
    expect(
        await ids({
          'kinds': [8],
          '#p': [carla.publicKey]
        }, 'q-premio-p'),
        [premio.id]);
    expect(
        await ids({
          'kinds': [30008],
          '#d': ['logros']
        }, 'q-set'),
        [set.id]);
    expect(
        await ids({
          'kinds': [10008],
          'authors': [beto.publicKey]
        }, 'q-perfil'),
        [perfil.id]);
    print('filtros #a/#p/#d + reemplazo 30009: OK');

    // Rechazos: OK false con NIP-58 y no se guardan.
    final coordAjena = '30009:${carla.publicKey}:bravery';
    final invalidos = <(String, NostrKeys, int, List<List<String>>)>[
      (
        '30009 sin d',
        ana,
        30009,
        [
          ['name', 'Sin d']
        ]
      ),
      (
        '30009 d duplicado',
        ana,
        30009,
        [
          ['d', 'x'],
          ['d', 'y']
        ]
      ),
      (
        '30009 image no URL',
        ana,
        30009,
        [
          ['d', 'x'],
          ['image', 'bravery.png']
        ]
      ),
      (
        '30009 dimensiones rotas',
        ana,
        30009,
        [
          ['d', 'x'],
          ['thumb', 'https://example.com/t.png', 'grande']
        ]
      ),
      (
        '30009 name duplicado',
        ana,
        30009,
        [
          ['d', 'x'],
          ['name', 'Uno'],
          ['name', 'Dos']
        ]
      ),
      (
        'premio sin a',
        ana,
        8,
        [
          ['p', beto.publicKey]
        ]
      ),
      (
        'premio de otro emisor',
        ana,
        8,
        [
          ['a', coordAjena],
          ['p', beto.publicKey]
        ]
      ),
      (
        'premio a no 30009',
        ana,
        8,
        [
          ['a', '30023:${ana.publicKey}:articulo'],
          ['p', beto.publicKey]
        ]
      ),
      (
        'premio sin p',
        ana,
        8,
        [
          ['a', coord]
        ]
      ),
      (
        'premio p roto',
        ana,
        8,
        [
          ['a', coord],
          ['p', 'xyz']
        ]
      ),
      (
        'premio p repetido',
        ana,
        8,
        [
          ['a', coord],
          ['p', beto.publicKey],
          ['p', beto.publicKey]
        ]
      ),
      (
        'perfil a sin e',
        beto,
        10008,
        [
          ['a', coord]
        ]
      ),
      (
        'perfil e huérfano',
        beto,
        10008,
        [
          ['e', premio.id]
        ]
      ),
      (
        'perfil a no 30009',
        beto,
        10008,
        [
          ['a', '30023:${ana.publicKey}:articulo'],
          ['e', premio.id]
        ]
      ),
      (
        'perfil par repetido',
        beto,
        10008,
        [
          ['a', coord],
          ['e', premio.id],
          ['a', coord],
          ['e', premio.id]
        ]
      ),
      (
        'set con a 30008',
        beto,
        30008,
        [
          ['d', 'otro'],
          ['a', coordSet],
          ['e', premio.id]
        ]
      ),
    ];
    var t = ahora + 10;
    for (final (nombre, claves, kind, tags) in invalidos) {
      final ev = Event.create(claves,
          kind: kind, content: '', tags: tags, createdAt: t++);
      final ok = await publicar(claves == ana ? cAna : cBeto, ev);
      print('rechazo $nombre: $ok');
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-58'), reason: nombre);
    }
    // Nada inválido pisó lo válido: sigue la edición, un premio,
    // un perfil y un set.
    expect(
        await ids({
          'kinds': [30009],
          'authors': [ana.publicKey]
        }, 'q-def2'),
        [edicion.id]);
    expect(
        await ids({
          'kinds': [8],
          'authors': [ana.publicKey]
        }, 'q-premios2'),
        [premio.id]);
    expect(
        await ids({
          'kinds': [10008],
          'authors': [beto.publicKey]
        }, 'q-perfil2'),
        [perfil.id]);
    expect(
        await ids({
          'kinds': [30008],
          'authors': [beto.publicKey]
        }, 'q-set2'),
        [set.id]);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(58));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
