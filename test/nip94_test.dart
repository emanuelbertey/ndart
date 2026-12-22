// NIP-94 file metadata test over WebSocket: Ana publishes
// complete kind 1063 (url/m/x/ox/size/dim/magnet/i/blurhash/
// thumb/image/summary/alt/fallback/service, arrives live and is
// queried by `#x`/`#m`), Beto publishes a minimal one (only the
// four mandatory) and another with parameterized MIME;
// rejections without storing (without url/m/x/ox, non-http url, uppercase
// MIME, broken x/ox, duplicate url, broken size/dim/magnet/i/
// thumb/fallback/service, repeated fallback or equal to
// url); NIP-11 declares 94 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-94: file metadata kind 1063', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    final hash = 'a' * 64;
    final hashOriginal = 'b' * 64;
    final infohash = 'c' * 40;

    cReader.send([
      'REQ',
      'archivos',
      {
        'kinds': [1063],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Complete, with every spec optional.
    final complete = Event.create(
      ana,
      kind: 1063,
      content: 'Foto del puerto',
      tags: [
        ['url', 'https://example.com/puerto.jpg'],
        ['m', 'image/jpeg'],
        ['x', hash],
        ['ox', hashOriginal],
        ['size', '123456'],
        ['dim', '1920x1080'],
        ['magnet', 'magnet:?xt=urn:btih:$infohash'],
        ['i', infohash],
        ['blurhash', 'LEHV6nWB2yk8pyo0adR*.7kCMdnj'],
        ['thumb', 'https://example.com/puerto-thumb.jpg', 'd' * 64],
        ['image', 'https://example.com/puerto-preview.jpg'],
        ['summary', 'Puerto al atardecer'],
        ['alt', 'Barcos amarrados al atardecer'],
        ['fallback', 'https://mirror.example.com/puerto.jpg'],
        ['service', 'nip96'],
        ['t', 'puerto'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, complete))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], complete.id);
    print('live file: ${live[2]['content']}');
    cReader.send(['CLOSE', 'archivos']);

    // 2) Minimal: only url/m/x/ox; and parameterized MIME.
    final minimum = Event.create(
      beto,
      kind: 1063,
      content: '',
      tags: [
        ['url', 'https://example.com/notas.txt'],
        ['m', 'text/plain; charset=utf-8'],
        ['x', 'e' * 64],
        ['ox', 'e' * 64],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, minimum))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [1063],
      '#x': [hash],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [1063],
      '#m': ['image/jpeg'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [1063],
      '#i': [infohash],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    print('#x/#m/#i queries: OK');

    // 3) Rejections: invalid shape is not stored.
    List<List<String>> base() => [
      ['url', 'https://example.com/x.bin'],
      ['m', 'application/octet-stream'],
      ['x', 'f' * 64],
      ['ox', 'f' * 64],
    ];
    List<List<String>> withoutTag(String name) =>
        base().where((t) => t[0] != name).toList();
    List<List<String>> withTag(List<String> tag) => [...base(), tag];
    List<List<String>> changes(String name, String value) => [
      for (final t in base())
        if (t[0] == name) [name, value] else t,
    ];

    final invalid = <(String, List<List<String>>)>[
      ('without url', withoutTag('url')),
      ('without m', withoutTag('m')),
      ('without x', withoutTag('x')),
      ('without ox', withoutTag('ox')),
      ('url not http', changes('url', 'ftp://example.com/x.bin')),
      ('url duplicada', withTag(['url', 'https://example.com/y.bin'])),
      ('uppercase m', changes('m', 'Image/JPEG')),
      ('m without subtype', changes('m', 'image')),
      ('x broken', changes('x', 'xyz')),
      ('ox broken', changes('ox', 'F' * 64)),
      ('size broken', withTag(['size', '12.5'])),
      ('size negativo', withTag(['size', '-1'])),
      ('dim broken', withTag(['dim', '1920*1080'])),
      ('dim cero', withTag(['dim', '0x1080'])),
      ('magnet without xt', withTag(['magnet', 'magnet:?dn=x'])),
      ('i broken', withTag(['i', 'xyz'])),
      ('blurhash with spaces', withTag(['blurhash', 'a b'])),
      ('thumb not http', withTag(['thumb', 'ftp://example.com/t.jpg'])),
      (
        'thumb hash broken',
        withTag(['thumb', 'https://example.com/t.jpg', 'xyz']),
      ),
      ('fallback not http', withTag(['fallback', 'magnet:?xt=urn:btih:x'])),
      (
        'fallback igual a url',
        withTag(['fallback', 'https://example.com/x.bin']),
      ),
      (
        'fallback repetido',
        [
          ...base(),
          ['fallback', 'https://mirror.example.com/x.bin'],
          ['fallback', 'https://mirror.example.com/x.bin'],
        ],
      ),
      ('service broken', withTag(['service', 'mi servicio'])),
      ('alt empty', withTag(['alt', ''])),
      (
        'size duplicado',
        [
          ...base(),
          ['size', '10'],
          ['size', '11'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 1063,
        content: 'x',
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-94'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [1063],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id, minimum.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(94));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
