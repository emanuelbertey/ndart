/// Test NIP-38 estados por WebSocket: Ana publica `general`
/// con enlace `r` (llega en vivo por `#d`), después `music`
/// con `r` spotify: y `expiration` futuro (convive con
/// general), actualiza `general` (reemplaza por autor+d, el
/// viejo no se sirve), lo limpia con content vacío (también
/// reemplaza) y Beto publica con enlace `p` y emoji custom;
/// filtros `#d`/`#p`/`#r`; rechazos sin guardar (sin d, d
/// duplicado, d con espacios, dos enlaces, r sin esquema,
/// p/e/a rotos, hint no ws, emoji roto/repetido, expirado
/// NIP-40); NIP-11 declara 38 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-38: estados general/music, reemplazo y limpieza', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    // El lector escucha estados general en vivo por #d.
    cLector.enviar([
      'REQ',
      'estados',
      {
        'kinds': [30315],
        '#d': ['general']
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) general con enlace r (ejemplo de la spec).
    final general = Event.create(ana,
        kind: 30315,
        content: 'Working on a new project',
        tags: [
          ['d', 'general'],
          ['r', 'https://nostr.world'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, general))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], general.id);
    print('en vivo estado general: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'estados']);

    // 2) music con r spotify: y expiration futuro: convive.
    final music = Event.create(ana,
        kind: 30315,
        content: 'Intergalactic - Beastie Boys',
        tags: [
          ['d', 'music'],
          ['r', 'spotify:search:Intergalactic%20-%20Beastie%20Boys'],
          ['expiration', '${ahora + 3600}'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, music))[2], isTrue);
    var r = await pedir(cLector, 'q1', {
      'kinds': [30315],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {general.id, music.id});

    // 3) Actualizar general reemplaza: el viejo no se sirve.
    final general2 = Event.create(ana,
        kind: 30315,
        content: 'Out of office',
        tags: [
          ['d', 'general']
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, general2))[2], isTrue);
    r = await pedir(cLector, 'q2', {
      'kinds': [30315],
      '#d': ['general']
    });
    expect(r.eventos.map((e) => e['id']), [general2.id]);

    // 4) Limpiar: content vacío reemplaza al anterior.
    final limpio = Event.create(ana,
        kind: 30315,
        content: '',
        tags: [
          ['d', 'general']
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, limpio))[2], isTrue);
    r = await pedir(cLector, 'q3', {
      'kinds': [30315],
      '#d': ['general']
    });
    expect(r.eventos.single['id'], limpio.id);
    expect(r.eventos.single['content'], '');

    // 5) Beto: enlace p a Ana + emoji custom en el contenido.
    final deBeto = Event.create(beto,
        kind: 30315,
        content: 'Con :wave: Ana',
        tags: [
          ['d', 'general'],
          ['p', ana.publicKey, 'ws://127.0.0.1'],
          ['emoji', 'wave', 'https://example.com/wave.png'],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cBeto, deBeto))[2], isTrue);
    r = await pedir(cLector, 'q4', {
      'kinds': [30315],
      '#p': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [deBeto.id]);
    r = await pedir(cLector, 'q5', {
      'kinds': [30315],
      '#r': ['spotify:search:Intergalactic%20-%20Beastie%20Boys']
    });
    expect(r.eventos.map((e) => e['id']), [music.id]);
    print('filtros #d/#p/#r + reemplazo + limpieza: OK');

    // Rechazos: ninguno se guarda ni pisa el estado válido.
    final invalidos = <(String, List<List<String>>, String)>[
      ('sin d', [], 'hola'),
      (
        'd duplicado',
        [
          ['d', 'general'],
          ['d', 'music']
        ],
        'hola'
      ),
      (
        'd con espacios',
        [
          ['d', 'mi estado']
        ],
        'hola'
      ),
      (
        'dos enlaces',
        [
          ['d', 'general'],
          ['r', 'https://example.com'],
          ['p', ana.publicKey]
        ],
        'hola'
      ),
      (
        'r sin esquema',
        [
          ['d', 'general'],
          ['r', 'example.com']
        ],
        'hola'
      ),
      (
        'p roto',
        [
          ['d', 'general'],
          ['p', 'xyz']
        ],
        'hola'
      ),
      (
        'e roto',
        [
          ['d', 'general'],
          ['e', 'xyz']
        ],
        'hola'
      ),
      (
        'a rota',
        [
          ['d', 'general'],
          ['a', '30315:xyz:general']
        ],
        'hola'
      ),
      (
        'hint no ws',
        [
          ['d', 'general'],
          ['p', ana.publicKey, 'https://example.com']
        ],
        'hola'
      ),
      (
        'emoji roto',
        [
          ['d', 'general'],
          ['emoji', 'wave', 'no-es-url']
        ],
        ':wave:'
      ),
      (
        'emoji repetido',
        [
          ['d', 'general'],
          ['emoji', 'wave', 'https://example.com/a.png'],
          ['emoji', 'wave', 'https://example.com/b.png']
        ],
        ':wave:'
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags, content) = invalidos[i];
      final ev = Event.create(ana,
          kind: 30315, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-38'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }
    // Expirado: lo corta NIP-40, no entra.
    final expirado = Event.create(ana,
        kind: 30315,
        content: 'tarde',
        tags: [
          ['d', 'music'],
          ['expiration', '${ahora - 10}'],
        ],
        createdAt: ahora + 30);
    final okExp = await publicar(cAna, expirado);
    expect(okExp[2], isFalse);
    expect(okExp[3], contains('NIP-40'));

    // Lo válido sigue intacto tras los rechazos.
    r = await pedir(cLector, 'q6', {
      'kinds': [30315],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {limpio.id, music.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(38));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
