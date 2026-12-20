/// NIP-71 video test over WebSocket: Ana publishes a complete
/// kind 21 (two imeta variants + HLS with the spec example MIME
/// + audio track with `l … ov` and waveform,
/// text-track, segment, origin, participant p, t/r,
/// content-warning; arrives live), Beto a minimal short 22 and
/// an addressable 34235 he later edits with the same `d`
/// (replaces, queried by `#d`/`#t`/`#p`), and a minimal 34236.
/// Rejections without storing: without/duplicate title, without
/// imeta, imeta without m or image m, audio only, waveform in
/// video, broken l track, addressable without d / empty d / double
/// d, broken published_at/duration, duplicate alt/content-warning,
/// broken text-track/segment/p/origin; NIP-11
/// declares 71 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-71: normal, short and editable addressable video', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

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

    cReader.send([
      'REQ',
      'videos',
      {
        'kinds': [21, 22, 34235, 34236]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Complete normal, with audio track and HLS.
    final normal = Event.create(ana,
        kind: 21,
        content: 'El puerto en video',
        tags: [
          ['title', 'Puerto al atardecer'],
          ['published_at', '$now'],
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
        createdAt: now);
    expect((await publish(cAna, normal))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], normal.id);
    print('live video 21: ${live[2]['content']}');
    cReader.send(['CLOSE', 'videos']);

    // 2) Minimal short and addressables; the 34235 is edited.
    final short = Event.create(beto,
        kind: 22,
        content: '',
        tags: [
          ['title', 'Ola'],
          ...imetaVideo('https://example.com/ola.mp4', '720x1280'),
        ],
        createdAt: now + 1);
    expect((await publish(cBeto, short))[2], isTrue);

    List<List<String>> tagsAddressable(String title, String url) => [
          ['d', 'puerto-2026'],
          ['title', title],
          ['t', 'puerto'],
          ['p', ana.publicKey],
          ...imetaVideo(url, '1920x1080'),
        ];
    final editable = Event.create(beto,
        kind: 34235,
        content: 'primera versión',
        tags: tagsAddressable('Puerto', 'https://example.com/puerto-v1.mp4'),
        createdAt: now + 2);
    expect((await publish(cBeto, editable))[2], isTrue);
    final edited = Event.create(beto,
        kind: 34235,
        content: 'versión corregida',
        tags: tagsAddressable(
            'Puerto corregido', 'https://example.com/puerto-v2.mp4'),
        createdAt: now + 3);
    expect((await publish(cBeto, edited))[2], isTrue);

    final shortAddressable = Event.create(ana,
        kind: 34236,
        content: 'corto editable',
        tags: [
          ['d', 'ola-1'],
          ['title', 'Ola editable'],
          ...imetaVideo('https://example.com/ola-1.mp4', '720x1280'),
        ],
        createdAt: now + 4);
    expect((await publish(cAna, shortAddressable))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [34235],
      '#d': ['puerto-2026']
    });
    expect(r.events.map((e) => e['id']).toSet(), {edited.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [21, 34235],
      '#t': ['puerto']
    });
    expect(r.events.map((e) => e['id']).toSet(), {normal.id, edited.id});
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [21, 34235],
      '#p': [carla.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {normal.id});
    print('addressable replaces by d; #d/#t/#p filters: OK');

    // 3) Rejections: invalid shape is not stored.
    List<List<String>> base() => [
          ['title', 'Video'],
          [
            'imeta',
            'url https://example.com/x.mp4',
            'm video/mp4',
            'x ${'1' * 64}',
          ],
        ];
    List<List<String>> withoutTag(String name) => [
          for (final t in base())
            if (t[0] != name) t
        ];
    List<List<String>> withTag(List<String> tag) => [...base(), tag];
    List<List<String>> imetaWith(List<String> imeta) => [
          ['title', 'Video'],
          imeta,
        ];

    final invalid = <(String, int, List<List<String>>)>[
      ('without title', 21, withoutTag('title')),
      ('title empty', 21, withTag(['title', '  '])..removeAt(0)),
      ('title duplicado', 21, withTag(['title', 'Otro'])),
      ('without imeta', 21, withoutTag('imeta')),
      (
        'imeta sin m',
        21,
        imetaWith(['imeta', 'url https://example.com/x.mp4', 'x ${'1' * 64}'])
      ),
      (
        'm de imagen',
        21,
        imetaWith(['imeta', 'url https://example.com/x.jpg', 'm image/jpeg'])
      ),
      (
        'solo audio',
        22,
        imetaWith(['imeta', 'url https://example.com/x.mp3', 'm audio/mp3'])
      ),
      (
        'waveform en video',
        21,
        imetaWith([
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
      ('addressable without d', 34235, base()),
      ('d empty', 34236, withTag(['d', ''])),
      (
        'doble d',
        34235,
        [
          ['d', 'uno'],
          ['d', 'dos'],
          ...base()
        ]
      ),
      ('published_at broken', 21, withTag(['published_at', 'ayer'])),
      (
        'published_at duplicado',
        21,
        [
          ...withTag(['published_at', '$now']),
          ['published_at', '$now']
        ]
      ),
      ('duration negativa', 21, withTag(['duration', '-3'])),
      (
        'alt duplicado',
        21,
        [
          ...withTag(['alt', 'uno']),
          ['alt', 'dos']
        ]
      ),
      (
        'content-warning duplicado',
        21,
        [
          ...withTag(['content-warning', 'a']),
          ['content-warning', 'b']
        ]
      ),
      (
        'text-track tipo roto',
        21,
        withTag(['text-track', 'https://example.com/x.vtt', 'karaoke'])
      ),
      (
        'text-track idioma roto',
        21,
        withTag(['text-track', 'https://example.com/x.vtt', 'captions', 'ES!'])
      ),
      ('text-track empty', 21, withTag(['text-track', ''])),
      (
        'segment fin antes que inicio',
        21,
        withTag(['segment', '00:00:10.000', '00:00:05.000', 'Mal'])
      ),
      ('segment broken format', 21, withTag(['segment', '0:10', '0:20', 'Mal'])),
      (
        'segment sin título',
        21,
        withTag(['segment', '00:00:00.000', '00:00:05.000', ''])
      ),
      (
        'segment miniatura rota',
        21,
        withTag([
          'segment',
          '00:00:00.000',
          '00:00:05.000',
          'Bien',
          'ftp://example.com/x.jpg'
        ])
      ),
      ('p broken', 21, withTag(['p', 'xyz'])),
      (
        'p repetido',
        21,
        [
          ...withTag(['p', carla.publicKey]),
          ['p', carla.publicKey]
        ]
      ),
      (
        'p hint roto',
        21,
        withTag(['p', carla.publicKey, 'https://relay.example.com'])
      ),
      ('origin without id', 21, withTag(['origin', 'youtube'])),
      (
        'origin url rota',
        21,
        withTag(['origin', 'youtube', 'abc', 'ftp://example.com/x'])
      ),
      (
        'origin duplicado',
        21,
        [
          ...withTag(['origin', 'youtube', 'abc']),
          ['origin', 'vimeo', 'def']
        ]
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, tags) = invalid[i];
      final ev = Event.create(ana,
          kind: kind,
          content: 'video roto',
          tags: tags,
          createdAt: now + 10 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-71'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [21, 22, 34235, 34236]
    });
    expect(r.events.map((e) => e['id']).toSet(),
        {normal.id, short.id, edited.id, shortAddressable.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(71));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
