/// Test NIP-A0 por WebSocket: mensaje de voz kind 1222
/// (ejemplo de la spec con imeta waveform/duration, voz sin
/// imeta con t/g) y respuesta kind 1244 con estructura
/// NIP-22 (primer nivel raíz=padre y anidada sobre otra
/// 1244), en vivo y por REQ, hilo por `#E` y respuestas
/// directas por `#e`. Rechazos sin guardar: content que no
/// es URL directa, imeta de otro audio o con m no de audio,
/// 1244 sin raíz/padre/K/P, padre ajeno que no es voz ni
/// comentario. NIP-11 declara A0 en supported_nip_extensions
/// (no es número; 65/66 no).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-A0: voz 1222 y respuesta 1244 (NIP-22)', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1222, 1244]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec: content URL .mp4 + imeta con la
    // misma url, waveform y duration.
    const urlRaiz =
        'https://blossom.primal.net/5fe7df0e46ee6b14b5a8b8b92939e84e3ca5e3950eb630299742325d5ed9891b.mp4';
    final raiz = Event.create(ana,
        kind: 1222,
        content: urlRaiz,
        tags: [
          [
            'imeta',
            'url $urlRaiz',
            'm audio/mp4',
            'waveform 0 7 35 8 100 100 49 8 4 16 8 10 7 2 20 10',
            'duration 8',
          ],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, raiz))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], raiz.id);
    expect(m[2]['content'], urlRaiz);

    // Sin imeta también vale; tags de otros NIP (t/g) pasan.
    final simple = Event.create(beto,
        kind: 1222,
        content: 'https://example.com/voz.ogg',
        tags: [
          ['t', 'saludo'],
          ['g', 'u4pruydqqvj'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, simple))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], simple.id);

    // Respuesta 1244 de primer nivel: raíz = padre = la voz
    // de Ana, mayúsculas y minúsculas (NIP-22).
    final respuesta = Event.create(beto,
        kind: 1244,
        content: 'https://example.com/respuesta.m4a',
        tags: [
          ['E', raiz.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', raiz.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, respuesta))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], respuesta.id);

    // Anidada: raíz sigue siendo la voz de Ana, padre es la
    // respuesta 1244 de Beto.
    final anidada = Event.create(ana,
        kind: 1244,
        content: 'https://example.com/otra.m4a',
        tags: [
          ['E', raiz.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', respuesta.id, '', beto.publicKey],
          ['k', '1244'],
          ['p', beto.publicKey],
          [
            'imeta',
            'url https://example.com/otra.m4a',
            'duration 3',
          ],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, anidada))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], anidada.id);
    cLector.enviar(['CLOSE', 'vivo']);
    print('en vivo: raíz spec, simple, respuesta y anidada');

    // Hilo completo por #E; directas a la raíz por #e.
    var r = await pedir(cLector, 'q1', {
      'kinds': [1244],
      '#E': [raiz.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {respuesta.id, anidada.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [1244],
      '#e': [raiz.id]
    });
    expect(r.eventos.map((e) => e['id']), [respuesta.id]);
    r = await pedir(cLector, 'q3', {
      'kinds': [1222, 1244]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {raiz.id, simple.id, respuesta.id, anidada.id});
    print('REQ #E hilo: 2; #e directas: 1; kinds: 4');

    // Forma inválida: no entra ni se guarda.
    final invalidos = <(String, int, String, List<List<String>>)>[
      ('content texto', 1222, 'escuchá esto', []),
      ('content vacío', 1222, '', []),
      ('content URL con texto', 1222, 'mirá https://example.com/voz.m4a', []),
      ('content no http', 1222, 'ftp://example.com/voz.m4a', []),
      (
        'imeta de otro audio',
        1222,
        'https://example.com/voz.m4a',
        [
          [
            'imeta',
            'url https://example.com/otro.m4a',
            'duration 3',
          ],
        ]
      ),
      (
        'imeta m de imagen',
        1222,
        'https://example.com/voz.m4a',
        [
          [
            'imeta',
            'url https://example.com/voz.m4a',
            'm image/jpeg',
          ],
        ]
      ),
      (
        '1244 sin raíz',
        1244,
        'https://example.com/r.m4a',
        [
          ['e', raiz.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
      (
        '1244 sin padre',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', raiz.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
        ]
      ),
      (
        '1244 sin K',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', raiz.id, '', ana.publicKey],
          ['P', ana.publicKey],
          ['e', raiz.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
      (
        '1244 sin P',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', raiz.id],
          ['K', '1222'],
          ['e', raiz.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
      (
        '1244 padre nota ajena',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', raiz.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', simple.id, '', beto.publicKey],
          ['k', '1'],
          ['p', beto.publicKey],
        ]
      ),
      (
        '1244 e no hex64',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', raiz.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', 'no-es-id'],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-A0'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q4', {
      'kinds': [1222, 1244]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {raiz.id, simple.id, respuesta.id, anidada.id});
    print('guardados solo los 4 válidos');

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('A0'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
