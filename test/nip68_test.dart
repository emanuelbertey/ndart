/// NIP-68 photos test over WebSocket: Ana publishes a complete
/// kind 20 from the spec example (two jpeg `imeta` with
/// thumbhash/blurhash/dim/alt/x/fallback and `annotate-user`,
/// content-warning, tagged p, loose mirror `m`/`x`,
/// t, location, g, language L/l; arrives live), Beto a
/// minimal webp without loose tags and Carla a png with
/// content-warning without reason; queried by `#m`/`#x`/
/// `#t`/`#g`/`#p`. Rejections without storing: without/duplicate/empty
/// title, without imeta, imeta without m or unaccepted m (video,
/// bmp), broken/out-of-range annotate-user, thumbhash with
/// spaces, loose m/x not mirroring or repeated/broken,
/// broken/repeated p/broken hint, duplicate content-warning,
/// duplicate/empty location, broken/repeated g; NIP-11 declares
/// 68 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-68: complete photo, minimal and #m/#x/#t/#g/#p filters', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();
    final hash1 = 'a' * 64;
    final hash2 = 'b' * 64;

    cReader.send([
      'REQ',
      'fotos',
      {
        'kinds': [20]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Complete, spec example shape.
    final complete = Event.create(ana,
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
        createdAt: now);
    expect((await publish(cAna, complete))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], complete.id);
    print('live photo 20: ${live[2]['content']}');
    cReader.send(['CLOSE', 'fotos']);

    // 2) Minimal webp without loose tags and png with warning without reason.
    final minimum = Event.create(beto,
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
        createdAt: now + 1);
    expect((await publish(cBeto, minimum))[2], isTrue);
    final withNotice = Event.create(carla,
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
        createdAt: now + 2);
    final cCarla = await rt.connect();
    expect((await publish(cCarla, withNotice))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [20],
      '#m': ['image/jpeg']
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [20],
      '#x': [hash2]
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [20],
      '#t': ['costa']
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id, withNotice.id});
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [20],
      '#g': ['d1r0']
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [20],
      '#p': [carla.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    print('#m/#x/#t/#g/#p filters: OK');

    // 3) Rejections: invalid shape is not stored.
    List<List<String>> base() => [
          ['title', 'Foto'],
          [
            'imeta',
            'url https://example.com/x.jpg',
            'm image/jpeg',
            'x ${'1' * 64}',
          ],
        ];
    List<List<String>> withoutTag(String name) => [
          for (final t in base())
            if (t[0] != name) t
        ];
    List<List<String>> withTag(List<String> tag) => [...base(), tag];
    List<List<String>> imetaWith(List<String> imeta) => [
          ['title', 'Foto'],
          imeta,
        ];

    final invalid = <(String, List<List<String>>)>[
      ('without title', withoutTag('title')),
      ('title empty', withTag(['title', '  '])..removeAt(0)),
      ('title duplicado', withTag(['title', 'Otro'])),
      ('without imeta', withoutTag('imeta')),
      (
        'imeta sin m',
        imetaWith(['imeta', 'url https://example.com/x.jpg', 'x ${'1' * 64}'])
      ),
      (
        'm de video',
        imetaWith(['imeta', 'url https://example.com/x.mp4', 'm video/mp4'])
      ),
      (
        'm bmp no aceptado',
        imetaWith(['imeta', 'url https://example.com/x.bmp', 'm image/bmp'])
      ),
      (
        'annotate-user pubkey rota',
        imetaWith([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'annotate-user xyz:0.5:0.5'
        ])
      ),
      (
        'annotate-user fuera de rango',
        imetaWith([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'annotate-user ${carla.publicKey}:1.5:0.5'
        ])
      ),
      (
        'annotate-user sin posición',
        imetaWith([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'annotate-user ${carla.publicKey}'
        ])
      ),
      (
        'thumbhash con espacios',
        imetaWith([
          'imeta',
          'url https://example.com/x.jpg',
          'm image/jpeg',
          'thumbhash abc def'
        ])
      ),
      ('loose m does not mirror', withTag(['m', 'image/png'])),
      ('loose m not accepted', withTag(['m', 'image/bmp'])),
      (
        'm suelto repetido',
        [
          ...withTag(['m', 'image/jpeg']),
          ['m', 'image/jpeg']
        ]
      ),
      ('loose x does not mirror', withTag(['x', '2' * 64])),
      ('broken loose x', withTag(['x', 'xyz'])),
      (
        'x suelto repetido',
        [
          ...withTag(['x', '1' * 64]),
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
      ('p broken', withTag(['p', 'xyz'])),
      (
        'p repetido',
        [
          ...withTag(['p', carla.publicKey]),
          ['p', carla.publicKey]
        ]
      ),
      ('p hint broken', withTag(['p', carla.publicKey, 'https://relay.example.com'])),
      (
        'content-warning duplicado',
        [
          ...withTag(['content-warning', 'a']),
          ['content-warning', 'b']
        ]
      ),
      (
        'location duplicada',
        [
          ...withTag(['location', 'Montevideo']),
          ['location', 'Salto']
        ]
      ),
      ('location empty', withTag(['location', '  '])),
      ('g broken', withTag(['g', 'D1R0!'])),
      (
        'g repetido',
        [
          ...withTag(['g', 'd1r0']),
          ['g', 'd1r0']
        ]
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(ana,
          kind: 20,
          content: 'foto rota',
          tags: tags,
          createdAt: now + 10 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-68'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [20]
    });
    expect(r.events.map((e) => e['id']).toSet(),
        {complete.id, minimum.id, withNotice.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(68));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
