/// Test NIP-68 fotos por WebSocket: Ana publica un kind 20
/// completo del ejemplo de la spec (dos `imeta` jpeg con
/// thumbhash/blurhash/dim/alt/x/fallback y `annotate-user`,
/// content-warning, p etiquetados, `m`/`x` sueltos espejo,
/// t, location, g, L/l de idioma; llega en vivo), Beto una
/// mínima webp sin tags sueltos y Carla una png con
/// content-warning sin motivo; se consulta por `#m`/`#x`/
/// `#t`/`#g`/`#p`. Rechazos sin guardar: sin/duplicado/vacío
/// title, sin imeta, imeta sin m o m no aceptado (video,
/// bmp), annotate-user roto/fuera de rango, thumbhash con
/// espacios, m/x sueltos que no espejan o repetidos/rotos,
/// p roto/repetido/hint roto, content-warning duplicado,
/// location duplicada/vacía, g roto/repetido; NIP-11 declara
/// 68 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-68: foto completa, mínima y filtros #m/#x/#t/#g/#p', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();
    final hash1 = 'a' * 64;
    final hash2 = 'b' * 64;

    cLector.enviar([
      'REQ',
      'fotos',
      {
        'kinds': [20]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Completa, forma del ejemplo de la spec.
    final completa = Event.create(ana,
        kind: 20,
        content: 'La costa al amanecer',
        tags: [
          ['title', 'Costa Rica'],
          [
            'imeta',
            'url https://nostr.build/i/my-image.jpg',
            'm image/jpeg',
            'thumbhash zOcFFIIKmXdCinaXaHcmcHUFSA==',
            'blurhash eVF\$^OI:{\$M{o#*0-nNFxakD-?xVM}WEWB%iNKxvR-oetmo#R-aen\$',
            'dim 3024x4032',
            'alt A scenic photo overlooking the coast of Costa Rica',
            'x $hash1',
            'fallback https://nostrcheck.me/alt1.jpg',
            'fallback https://void.cat/alt1.jpg',
          ],
          [
            'imeta',
            'url https://nostr.build/i/my-image2.jpg',
            'm image/jpeg',
            'thumbhash zOcFFIIKmXgzmWaXWIcmcFQEGA',
            'dim 3024x4032',
            'alt Another scenic photo',
            'x $hash2',
            'fallback https://nostrcheck.me/alt2.jpg',
            'annotate-user ${carla.publicKey}:0.25:0.75',
          ],
          ['content-warning', 'ninguno, es de prueba'],
          ['p', carla.publicKey, 'wss://relay.example.com'],
          ['p', beto.publicKey],
          ['m', 'image/jpeg'],
          ['x', hash1],
          ['x', hash2],
          ['t', 'costa'],
          ['location', 'Puntarenas, Costa Rica'],
          ['g', 'd1r0'],
          ['L', 'ISO-639-1'],
          ['l', 'es', 'ISO-639-1'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, completa))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], completa.id);
    print('en vivo foto 20: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'fotos']);

    // 2) Mínima webp sin tags sueltos y png con aviso sin motivo.
    final minima = Event.create(beto,
        kind: 20,
        content: '',
        tags: [
          ['title', 'Ola'],
          [
            'imeta',
            'url https://example.com/ola.webp',
            'm image/webp',
          ],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, minima))[2], isTrue);
    final conAviso = Event.create(carla,
        kind: 20,
        content: 'dibujo',
        tags: [
          ['title', 'Dibujo'],
          [
            'imeta',
            'url https://example.com/dibujo.png',
            'm image/png',
            'x ${'c' * 64}',
          ],
          ['content-warning'],
          ['t', 'costa'],
        ],
        createdAt: ahora + 2);
    final cCarla = await rt.conectar();
    expect((await publicar(cCarla, conAviso))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [20],
      '#m': ['image/jpeg']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completa.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [20],
      '#x': [hash2]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completa.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [20],
      '#t': ['costa']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completa.id, conAviso.id});
    r = await pedir(cLector, 'q4', {
      'kinds': [20],
      '#g': ['d1r0']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completa.id});
    r = await pedir(cLector, 'q5', {
      'kinds': [20],
      '#p': [carla.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completa.id});
    print('filtros #m/#x/#t/#g/#p: OK');

    // 3) Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['title', 'Foto'],
          [
            'imeta',
            'url https://example.com/x.jpg',
            'm image/jpeg',
            'x ${'1' * 64}',
          ],
        ];
    List<List<String>> sin(String nombre) => [
          for (final t in base())
            if (t[0] != nombre) t
        ];
    List<List<String>> con(List<String> tag) => [...base(), tag];
    List<List<String>> imetaCon(List<String> imeta) => [
          ['title', 'Foto'],
          imeta,
        ];

    final invalidos = <(String, List<List<String>>)>[
      ('sin title', sin('title')),
      ('title vacío', con(['title', '  '])..removeAt(0)),
      ('title duplicado', con(['title', 'Otro'])),
      ('sin imeta', sin('imeta')),
      (
        'imeta sin m',
        imetaCon(['imeta', 'url https://example.com/x.jpg', 'x ${'1' * 64}'])
      ),
      (
        'm de video',
        imetaCon(['imeta', 'url https://example.com/x.mp4', 'm video/mp4'])
      ),
      (
        'm bmp no aceptado',
        imetaCon(['imeta', 'url https://example.com/x.bmp', 'm image/bmp'])
      ),
      (
        'annotate-user pubkey rota',
        imetaCon([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'annotate-user xyz:0.5:0.5'
        ])
      ),
      (
        'annotate-user fuera de rango',
        imetaCon([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'annotate-user ${carla.publicKey}:1.5:0.5'
        ])
      ),
      (
        'annotate-user sin posición',
        imetaCon([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'annotate-user ${carla.publicKey}'
        ])
      ),
      (
        'thumbhash con espacios',
        imetaCon([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'thumbhash abc def'
        ])
      ),
      ('m suelto no espeja', con(['m', 'image/png'])),
      ('m suelto no aceptado', con(['m', 'image/bmp'])),
      (
        'm suelto repetido',
        [
          ...con(['m', 'image/jpeg']),
          ['m', 'image/jpeg']
        ]
      ),
      ('x suelto no espeja', con(['x', '2' * 64])),
      ('x suelto roto', con(['x', 'xyz'])),
      (
        'x suelto repetido',
        [
          ...con(['x', '1' * 64]),
          ['x', '1' * 64]
        ]
      ),
      (
        'x suelto sin x en imeta',
        [
          ['title', 'Foto'],
          ['imeta', 'url https://example.com/x.jpg', 'm image/jpeg'],
          ['x', '1' * 64],
        ]
      ),
      ('p roto', con(['p', 'xyz'])),
      (
        'p repetido',
        [
          ...con(['p', carla.publicKey]),
          ['p', carla.publicKey]
        ]
      ),
      ('p hint roto', con(['p', carla.publicKey, 'https://relay.example.com'])),
      (
        'content-warning duplicado',
        [
          ...con(['content-warning', 'a']),
          ['content-warning', 'b']
        ]
      ),
      (
        'location duplicada',
        [
          ...con(['location', 'Montevideo']),
          ['location', 'Salto']
        ]
      ),
      ('location vacía', con(['location', '  '])),
      ('g roto', con(['g', 'D1R0!'])),
      (
        'g repetido',
        [
          ...con(['g', 'd1r0']),
          ['g', 'd1r0']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: 20,
          content: 'foto rota',
          tags: tags,
          createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-68'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q6', {
      'kinds': [20]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {completa.id, minima.id, conAviso.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(68));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
