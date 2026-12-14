/// Test NIP-92 adjuntos `imeta` por WebSocket: Ana publica una
/// nota kind 1 con dos adjuntos completos (foto con todos los
/// campos NIP-94 + video con duration/bitrate/waveform de
/// NIP-71, llega en vivo), Beto un perfil kind 0 con `imeta`
/// para picture y banner (sección de perfil de la spec) y
/// otro una nota mínima (url + m, sin la URL en el content:
/// matchear es SHOULD y el cliente MAY ignorarla, el relay no
/// rechaza); rechazos sin guardar (imeta vacío, solo url, sin
/// url, url/campo singular repetidos, dos imeta misma url,
/// entrada sin espacio o con clave en mayúscula, url/m/x/ox/
/// size/dim/magnet/i/blurhash/thumb/image/fallback/service/
/// duration/bitrate/waveform rotos, fallback igual a url o
/// repetido); NIP-11 declara 92 (no 65/66).
import 'dart:convert';

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-92: adjuntos imeta en nota y perfil', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    final foto = 'https://example.com/puerto.jpg';
    final video = 'https://example.com/puerto.mp4';
    final hash = 'a' * 64;
    final infohash = 'c' * 40;

    cLector.enviar([
      'REQ',
      'notas',
      {
        'kinds': [1]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Nota con foto completa y video con campos de NIP-71.
    final nota = Evento.crear(ana,
        kind: 1,
        content: 'El puerto hoy $foto y en video $video',
        tags: [
          [
            'imeta',
            'url $foto',
            'm image/jpeg',
            'x $hash',
            'ox ${'b' * 64}',
            'size 123456',
            'dim 1920x1080',
            'magnet magnet:?xt=urn:btih:$infohash',
            'i $infohash',
            'blurhash LEHV6nWB2yk8pyo0adR*.7kCMdnj',
            'thumb https://example.com/puerto-thumb.jpg ${'d' * 64}',
            'image https://example.com/puerto-preview.jpg',
            'image https://mirror.example.com/puerto-preview.jpg',
            'summary Puerto al atardecer',
            'alt Barcos amarrados al atardecer',
            'fallback https://mirror.example.com/puerto.jpg',
            'fallback https://otro.example.com/puerto.jpg',
            'service nip96',
          ],
          [
            'imeta',
            'url $video',
            'm video/mp4',
            'x ${'e' * 64}',
            'dim 1280x720',
            'duration 29.223',
            'bitrate 2500000',
            'waveform 0 12 40 87 40 12 0',
            'image https://example.com/puerto-poster.jpg',
          ],
          ['t', 'puerto'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, nota))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], nota.id);
    print('en vivo nota con imeta: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'notas']);

    // 2) Perfil kind 0: imeta de picture y de banner.
    final picture = 'https://example.com/avatar.jpg';
    final banner = 'https://example.com/banner.webp';
    final perfil = Evento.crear(beto,
        kind: 0,
        content:
            jsonEncode({'name': 'beto', 'picture': picture, 'banner': banner}),
        tags: [
          [
            'imeta',
            'url $picture',
            'm image/jpeg',
            'x ${'f' * 64}',
            'dim 400x400',
            'fallback https://mirror.example.com/avatar.jpg',
          ],
          [
            'imeta',
            'url $banner',
            'm image/webp',
            'dim 1500x500',
            'alt Banner del puerto',
          ],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, perfil))[2], isTrue);

    // 3) Mínimo (url + m) y URL fuera del content: entra igual.
    final minima = Evento.crear(beto,
        kind: 1,
        content: 'sin link en el texto',
        tags: [
          ['imeta', 'url https://example.com/suelta.png', 'm image/png'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, minima))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [0],
      'authors': [beto.publica]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {perfil.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [1],
      'authors': [ana.publica]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {nota.id});
    print('consultas perfil/nota con imeta: OK');

    // 4) Rechazos: forma inválida no se guarda.
    List<String> base() => [
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'x ${'1' * 64}',
        ];
    List<List<String>> con(String entrada) => [
          [...base(), entrada]
        ];
    List<List<String>> cambia(String clave, String entrada) => [
          [
            for (final e in base())
              if (e.startsWith('$clave ')) entrada else e
          ]
        ];

    final invalidas = <(String, List<List<String>>)>[
      (
        'imeta vacío',
        [
          ['imeta']
        ]
      ),
      (
        'solo url',
        [
          ['imeta', 'url https://example.com/x.jpg']
        ]
      ),
      (
        'sin url',
        [
          ['imeta', 'm image/jpeg', 'x ${'1' * 64}']
        ]
      ),
      ('url repetida en el tag', con('url https://example.com/y.jpg')),
      (
        'campo singular repetido',
        [
          [...base(), 'dim 10x10', 'dim 20x20']
        ]
      ),
      ('dos imeta misma url', [base(), base()]),
      ('entrada sin espacio', con('dim1920x1080')),
      ('entrada con doble espacio', con('dim  1920x1080')),
      ('clave en mayúscula', cambia('m', 'M image/jpeg')),
      ('url no http', cambia('url', 'url ftp://example.com/x.jpg')),
      ('m en mayúscula', cambia('m', 'm Image/JPEG')),
      ('x roto', cambia('x', 'x xyz')),
      ('ox roto', con('ox ${'F' * 64}')),
      ('size roto', con('size 12.5')),
      ('dim rota', con('dim 1920*1080')),
      ('dim cero', con('dim 0x1080')),
      ('magnet sin xt', con('magnet magnet:?dn=x')),
      ('i roto', con('i xyz')),
      ('blurhash con espacios', con('blurhash a b')),
      ('thumb no http', con('thumb ftp://example.com/t.jpg')),
      ('thumb hash roto', con('thumb https://example.com/t.jpg xyz')),
      (
        'image repetida igual',
        [
          [
            ...base(),
            'image https://example.com/p.jpg',
            'image https://example.com/p.jpg',
          ]
        ]
      ),
      ('fallback igual a url', con('fallback https://example.com/x.jpg')),
      (
        'fallback repetido',
        [
          [
            ...base(),
            'fallback https://mirror.example.com/x.jpg',
            'fallback https://mirror.example.com/x.jpg',
          ]
        ]
      ),
      ('service con espacios', con('service mi servicio')),
      ('alt vacío', con('alt ')),
      ('duration negativa', con('duration -1.5')),
      ('bitrate roto', con('bitrate 2.5')),
      ('waveform con letra', con('waveform 0 12 x 40')),
    ];
    for (var i = 0; i < invalidas.length; i++) {
      final (nombre, tags) = invalidas[i];
      final ev = Evento.crear(ana,
          kind: 1,
          content: 'https://example.com/x.jpg',
          tags: tags,
          createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-92'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q3', {
      'kinds': [1]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {nota.id, minima.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(92));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
