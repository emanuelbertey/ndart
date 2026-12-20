/// NIP-92 `imeta` attachments test over WebSocket: Ana publishes a
/// kind 1 note with two complete attachments (photo with every
/// NIP-94 field + video with NIP-71 duration/bitrate/waveform,
/// arrives live), Beto a kind 0 profile with `imeta`
/// for picture and banner (spec profile section) and
/// another a minimal note (url + m, without the URL in content:
/// matching is SHOULD and the client MAY ignore it, the relay does not
/// reject); rejections without storing (empty imeta, url only, without
/// url, repeated url/singular field, two imeta same url,
/// entry without space or with uppercase key, broken url/m/x/ox/
/// size/dim/magnet/i/blurhash/thumb/image/fallback/service/
/// duration/bitrate/waveform, fallback equal to url or
/// repeated); NIP-11 declares 92 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-92: imeta attachments in note and profile', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    final photo = 'https://example.com/puerto.jpg';
    final video = 'https://example.com/puerto.mp4';
    final hash = 'a' * 64;
    final infohash = 'c' * 40;

    cReader.send([
      'REQ',
      'notas',
      {
        'kinds': [1]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Note with complete photo and video with NIP-71 fields.
    final note = Event.create(ana,
        kind: 1,
        content: 'El puerto hoy $photo y en video $video',
        tags: [
          [
            'imeta',
            'url $photo',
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
        createdAt: now);
    expect((await publish(cAna, note))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], note.id);
    print('live note with imeta: ${live[2]['content']}');
    cReader.send(['CLOSE', 'notas']);

    // 2) Kind 0 profile: picture and banner imeta.
    final picture = 'https://example.com/avatar.jpg';
    final banner = 'https://example.com/banner.webp';
    final profile = Event.create(beto,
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
        createdAt: now + 1);
    expect((await publish(cBeto, profile))[2], isTrue);

    // 3) Minimal (url + m) and URL outside content: gets in anyway.
    final minimum = Event.create(beto,
        kind: 1,
        content: 'sin link en el texto',
        tags: [
          ['imeta', 'url https://example.com/suelta.png', 'm image/png'],
        ],
        createdAt: now + 2);
    expect((await publish(cBeto, minimum))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [0],
      'authors': [beto.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {profile.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [1],
      'authors': [ana.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {note.id});
    print('profile/note with imeta queries: OK');

    // 4) Rejections: invalid shape is not stored.
    List<String> base() => [
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'x ${'1' * 64}',
        ];
    List<List<String>> withTag(String input) => [
          [...base(), input]
        ];
    List<List<String>> changes(String key, String input) => [
          [
            for (final e in base())
              if (e.startsWith('$key ')) input else e
          ]
        ];

    final invalid = <(String, List<List<String>>)>[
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
      ('repeated url in the tag', withTag('url https://example.com/y.jpg')),
      (
        'campo singular repetido',
        [
          [...base(), 'dim 10x10', 'dim 20x20']
        ]
      ),
      ('dos imeta misma url', [base(), base()]),
      ('entry without space', withTag('dim1920x1080')),
      ('entry with double space', withTag('dim  1920x1080')),
      ('uppercase key', changes('m', 'M image/jpeg')),
      ('url not http', changes('url', 'url ftp://example.com/x.jpg')),
      ('uppercase m', changes('m', 'm Image/JPEG')),
      ('x broken', changes('x', 'x xyz')),
      ('ox broken', withTag('ox ${'F' * 64}')),
      ('size broken', withTag('size 12.5')),
      ('dim broken', withTag('dim 1920*1080')),
      ('dim cero', withTag('dim 0x1080')),
      ('magnet without xt', withTag('magnet magnet:?dn=x')),
      ('i broken', withTag('i xyz')),
      ('blurhash with spaces', withTag('blurhash a b')),
      ('thumb not http', withTag('thumb ftp://example.com/t.jpg')),
      ('thumb hash broken', withTag('thumb https://example.com/t.jpg xyz')),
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
      ('fallback igual a url', withTag('fallback https://example.com/x.jpg')),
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
      ('service with spaces', withTag('service mi servicio')),
      ('alt empty', withTag('alt ')),
      ('duration negativa', withTag('duration -1.5')),
      ('bitrate broken', withTag('bitrate 2.5')),
      ('waveform with letter', withTag('waveform 0 12 x 40')),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(ana,
          kind: 1,
          content: 'https://example.com/x.jpg',
          tags: tags,
          createdAt: now + 10 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-92'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [1]
    });
    expect(r.events.map((e) => e['id']).toSet(), {note.id, minimum.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(92));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
