/// Test NIP-71 video por WebSocket: Ana publica un kind 21
/// completo (dos variantes imeta + HLS con el MIME del ejemplo
/// de la spec + pista de audio con `l … ov` y waveform,
/// text-track, segment, origin, participante p, t/r,
/// content-warning; llega en vivo), Beto un corto 22 mínimo y
/// un direccionable 34235 que después edita con el mismo `d`
/// (reemplaza, se consulta por `#d`/`#t`/`#p`), y un 34236
/// mínimo. Rechazos sin guardar: sin/duplicado title, sin
/// imeta, imeta sin m o m de imagen, solo audio, waveform en
/// video, pista l rota, direccionable sin d / d vacío / doble
/// d, published_at/duration rotos, alt/content-warning
/// duplicados, text-track/segment/p/origin rotos; NIP-11
/// declara 71 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-71: video normal, corto y direccionable editable', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    List<List<String>> imetaVideo(String url, String dim) => [
          [
            'imeta',
            'url $url',
            'm video/mp4',
            'x ${'a' * 64}',
            'dim $dim',
            'duration 29.223',
            'bitrate 2500000',
            'image https://example.com/puerto-poster.jpg',
            'fallback https://mirror.example.com/puerto.mp4',
            'service nip96',
          ]
        ];

    cLector.enviar([
      'REQ',
      'videos',
      {
        'kinds': [21, 22, 34235, 34236]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Normal completo, con pista de audio y HLS.
    final normal = Event.create(ana,
        kind: 21,
        content: 'El puerto en video',
        tags: [
          ['title', 'Puerto al atardecer'],
          ['published_at', '$ahora'],
          ['alt', 'Barcos amarrados al atardecer'],
          ['duration', '29.223'],
          ...imetaVideo('https://example.com/puerto-1080.mp4', '1920x1080'),
          [
            'imeta',
            'url https://example.com/puerto.m3u8',
            'm application/x-mpegURL',
            'x ${'b' * 64}',
            'duration 29.21',
          ],
          [
            'imeta',
            'url https://example.com/puerto-es.mp3',
            'm audio/mp3',
            'x ${'c' * 64}',
            'l es ISO-639-1 ov',
            'waveform 0 12 40 87 40 12 0',
            'duration 29.24',
          ],
          ['text-track', 'https://example.com/puerto-es.vtt', 'captions', 'es'],
          [
            'segment',
            '00:00:00.000',
            '00:00:10.500',
            'Llegada',
            'https://example.com/segmento.jpg'
          ],
          ['segment', '00:00:10.500', '00:00:29.223', 'Atardecer'],
          ['content-warning', 'ninguno, es de prueba'],
          ['origin', 'youtube', 'abc123', 'https://youtube.com/watch?v=abc123'],
          ['p', carla.publicKey, 'wss://relay.example.com'],
          ['t', 'puerto'],
          ['r', 'https://example.com/puerto'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, normal))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], normal.id);
    print('en vivo video 21: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'videos']);

    // 2) Corto mínimo y direccionables; el 34235 se edita.
    final corto = Event.create(beto,
        kind: 22,
        content: '',
        tags: [
          ['title', 'Ola'],
          ...imetaVideo('https://example.com/ola.mp4', '720x1280'),
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, corto))[2], isTrue);

    List<List<String>> tagsDireccionable(String titulo, String url) => [
          ['d', 'puerto-2026'],
          ['title', titulo],
          ['t', 'puerto'],
          ['p', ana.publicKey],
          ...imetaVideo(url, '1920x1080'),
        ];
    final editable = Event.create(beto,
        kind: 34235,
        content: 'primera versión',
        tags: tagsDireccionable('Puerto', 'https://example.com/puerto-v1.mp4'),
        createdAt: ahora + 2);
    expect((await publicar(cBeto, editable))[2], isTrue);
    final editado = Event.create(beto,
        kind: 34235,
        content: 'versión corregida',
        tags: tagsDireccionable(
            'Puerto corregido', 'https://example.com/puerto-v2.mp4'),
        createdAt: ahora + 3);
    expect((await publicar(cBeto, editado))[2], isTrue);

    final cortoDireccionable = Event.create(ana,
        kind: 34236,
        content: 'corto editable',
        tags: [
          ['d', 'ola-1'],
          ['title', 'Ola editable'],
          ...imetaVideo('https://example.com/ola-1.mp4', '720x1280'),
        ],
        createdAt: ahora + 4);
    expect((await publicar(cAna, cortoDireccionable))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [34235],
      '#d': ['puerto-2026']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {editado.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [21, 34235],
      '#t': ['puerto']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {normal.id, editado.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [21, 34235],
      '#p': [carla.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {normal.id});
    print('direccionable reemplaza por d; filtros #d/#t/#p: OK');

    // 3) Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['title', 'Video'],
          [
            'imeta',
            'url https://example.com/x.mp4',
            'm video/mp4',
            'x ${'1' * 64}',
          ],
        ];
    List<List<String>> sin(String nombre) => [
          for (final t in base())
            if (t[0] != nombre) t
        ];
    List<List<String>> con(List<String> tag) => [...base(), tag];
    List<List<String>> imetaCon(List<String> imeta) => [
          ['title', 'Video'],
          imeta,
        ];

    final invalidos = <(String, int, List<List<String>>)>[
      ('sin title', 21, sin('title')),
      ('title vacío', 21, con(['title', '  '])..removeAt(0)),
      ('title duplicado', 21, con(['title', 'Otro'])),
      ('sin imeta', 21, sin('imeta')),
      (
        'imeta sin m',
        21,
        imetaCon(['imeta', 'url https://example.com/x.mp4', 'x ${'1' * 64}'])
      ),
      (
        'm de imagen',
        21,
        imetaCon(['imeta', 'url https://example.com/x.jpg', 'm image/jpeg'])
      ),
      (
        'solo audio',
        22,
        imetaCon(['imeta', 'url https://example.com/x.mp3', 'm audio/mp3'])
      ),
      (
        'waveform en video',
        21,
        imetaCon([
          'imeta',
          'url https://example.com/x.mp4',
          'm video/mp4',
          'waveform 0 12 40'
        ])
      ),
      (
        'pista l rota',
        21,
        [
          ...base(),
          [
            'imeta',
            'url https://example.com/x.mp3',
            'm audio/mp3',
            'l ESPAÑOL ov extra'
          ]
        ]
      ),
      ('direccionable sin d', 34235, base()),
      ('d vacío', 34236, con(['d', ''])),
      (
        'doble d',
        34235,
        [
          ['d', 'uno'],
          ['d', 'dos'],
          ...base()
        ]
      ),
      ('published_at roto', 21, con(['published_at', 'ayer'])),
      (
        'published_at duplicado',
        21,
        [
          ...con(['published_at', '$ahora']),
          ['published_at', '$ahora']
        ]
      ),
      ('duration negativa', 21, con(['duration', '-3'])),
      (
        'alt duplicado',
        21,
        [
          ...con(['alt', 'uno']),
          ['alt', 'dos']
        ]
      ),
      (
        'content-warning duplicado',
        21,
        [
          ...con(['content-warning', 'a']),
          ['content-warning', 'b']
        ]
      ),
      (
        'text-track tipo roto',
        21,
        con(['text-track', 'https://example.com/x.vtt', 'karaoke'])
      ),
      (
        'text-track idioma roto',
        21,
        con(['text-track', 'https://example.com/x.vtt', 'captions', 'ES!'])
      ),
      ('text-track vacío', 21, con(['text-track', ''])),
      (
        'segment fin antes que inicio',
        21,
        con(['segment', '00:00:10.000', '00:00:05.000', 'Mal'])
      ),
      ('segment formato roto', 21, con(['segment', '0:10', '0:20', 'Mal'])),
      (
        'segment sin título',
        21,
        con(['segment', '00:00:00.000', '00:00:05.000', ''])
      ),
      (
        'segment miniatura rota',
        21,
        con([
          'segment',
          '00:00:00.000',
          '00:00:05.000',
          'Bien',
          'ftp://example.com/x.jpg'
        ])
      ),
      ('p roto', 21, con(['p', 'xyz'])),
      (
        'p repetido',
        21,
        [
          ...con(['p', carla.publicKey]),
          ['p', carla.publicKey]
        ]
      ),
      (
        'p hint roto',
        21,
        con(['p', carla.publicKey, 'https://relay.example.com'])
      ),
      ('origin sin id', 21, con(['origin', 'youtube'])),
      (
        'origin url rota',
        21,
        con(['origin', 'youtube', 'abc', 'ftp://example.com/x'])
      ),
      (
        'origin duplicado',
        21,
        [
          ...con(['origin', 'youtube', 'abc']),
          ['origin', 'vimeo', 'def']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind,
          content: 'video roto',
          tags: tags,
          createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-71'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q4', {
      'kinds': [21, 22, 34235, 34236]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {normal.id, corto.id, editado.id, cortoDireccionable.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(71));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
