// NIP-B7 test over WebSocket: the Blossom list kind
// 10063 (BUD-03) with two servers in preference
// order gets in live, replaces on edit and the
// old one does not clobber; served by author+kind with tag
// order intact. Client helpers: hash = last
// 64-hex occurrence in the URL and alternative URLs on
// the list servers keeping the extension.
// Rejections without storing or clobbering the valid: without `server`,
// `server` ws(s)/without host/with blanks/with credentials/
// with query/with fragment, exact repeated and disguised
// (trailing slash, uppercase) and tag with extra elements.
// NIP-11 declares B7 in extensions (not 65/66).
import 'package:ndart/blossom.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-B7: Blossom list 10063 and recovery by hash', () async {
    final rt = await start();
    addTearDown(rt.close);
    final author = NostrKeys.generate();
    final other = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAuthor = await rt.connect();
    final cOther = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [10063],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec example (BUD-03), with own keys.
    final list = Event.create(
      author,
      kind: 10063,
      content: '',
      tags: [
        ['server', 'https://blossom.ejemplo.com'],
        ['server', 'https://cdn.ejemplo.com'],
      ],
      createdAt: now,
    );
    expect((await publish(cAuthor, list))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], list.id);
    expect(blossomServers(list), [
      'https://blossom.ejemplo.com',
      'https://cdn.ejemplo.com',
    ]);

    // Edit: replaces (10063 is replaceable); the new
    // order is the new preference and the old one does not clobber.
    final list2 = Event.create(
      author,
      kind: 10063,
      content: '',
      tags: [
        ['server', 'https://cdn.ejemplo.com'],
        ['server', 'https://blossom.ejemplo.com/base'],
        ['server', 'http://local.ejemplo.com:3000'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cAuthor, list2))[2], isTrue);
    expect((await cReader.next())[2]['id'], list2.id);
    final old = Event.create(
      author,
      kind: 10063,
      content: '',
      tags: [
        ['server', 'https://viejo.ejemplo.com'],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cAuthor, old))[2], isTrue);
    cReader.send(['CLOSE', 'vivo']);

    // Another author list coexists (one per author).
    final listOther = Event.create(
      other,
      kind: 10063,
      content: '',
      tags: [
        ['server', 'https://otro.ejemplo.com'],
      ],
      createdAt: now + 11,
    );
    expect((await publish(cOther, listOther))[2], isTrue);

    var request = await reqUntilEose(cReader, 'lista', {
      'kinds': [10063],
      'authors': [author.publicKey],
    });
    expect(request.events.map((e) => e['id']), [list2.id]);
    expect(request.events.single['tags'], list2.tags);
    request = await reqUntilEose(cReader, 'todas', {
      'kinds': [10063],
    });
    expect(request.events.map((e) => e['id']).toSet(), {
      list2.id,
      listOther.id,
    });
    print('B7: list 10063 live, replaces and order intact');

    // BUD-03 helpers: last 64-hex occurrence and
    // alternatives in order, with extension and without repeats.
    const hash =
        'b1674191a88ec5cdd733e4240a81803105dc412d6c6708d53ab94fc248f4f553';
    const otherHash =
        'ec4425ff5e9446080d2f70440188e3ca5d6da8713db7bdeef73d0ed54d9093f0';
    expect(blossomHashFromUrl('https://cdn.ejemplo.com/$hash.pdf'), hash);
    expect(
      blossomHashFromUrl(
        'https://cdn.ejemplo.com/user/$otherHash/media/$hash.pdf',
      ),
      hash,
    );
    expect(blossomHashFromUrl('https://cdn.ejemplo.com/sin-hash'), isNull);
    expect(
      blossomAlternativeUrls(
        'https://roto.ejemplo.com/$hash.png',
        blossomServers(list2),
      ),
      [
        'https://cdn.ejemplo.com/$hash.png',
        'https://blossom.ejemplo.com/base/$hash.png',
        'http://local.ejemplo.com:3000/$hash.png',
      ],
    );
    expect(
      blossomAlternativeUrls('https://roto.ejemplo.com/media/$hash', [
        'https://a.ejemplo.com/',
        'https://A.ejemplo.com',
        'no-es-url',
      ]),
      ['https://a.ejemplo.com/$hash'],
    );
    expect(
      blossomAlternativeUrls('https://roto.ejemplo.com/x', const []),
      isEmpty,
    );
    print('B7: hash last occurrence and alternative URLs OK');

    final invalid = <(String, List<List<String>>)>[
      ('without server', []),
      (
        'server ws',
        [
          ['server', 'wss://blossom.ejemplo.com'],
        ],
      ),
      (
        'server sin host',
        [
          ['server', 'https://'],
        ],
      ),
      (
        'server con blancos',
        [
          ['server', 'https://blossom .ejemplo.com'],
        ],
      ),
      (
        'server con credenciales',
        [
          ['server', 'https://user:pass@blossom.ejemplo.com'],
        ],
      ),
      (
        'server con query',
        [
          ['server', 'https://blossom.ejemplo.com/?token=1'],
        ],
      ),
      (
        'server con fragmento',
        [
          ['server', 'https://blossom.ejemplo.com/#x'],
        ],
      ),
      (
        'server repetido',
        [
          ['server', 'https://blossom.ejemplo.com'],
          ['server', 'https://blossom.ejemplo.com'],
        ],
      ),
      (
        'repetido con barra final',
        [
          ['server', 'https://blossom.ejemplo.com'],
          ['server', 'https://blossom.ejemplo.com/'],
        ],
      ),
      (
        'repetido con mayúsculas',
        [
          ['server', 'https://blossom.ejemplo.com'],
          ['server', 'HTTPS://BLOSSOM.ejemplo.com'],
        ],
      ),
      (
        'server con elemento de más',
        [
          ['server', 'https://blossom.ejemplo.com', 'extra'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(
        author,
        kind: 10063,
        content: '',
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cAuthor, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-B7'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    // Nothing rejected clobbered the valid list.
    request = await reqUntilEose(cReader, 'final', {
      'kinds': [10063],
      'authors': [author.publicKey],
    });
    expect(request.events.map((e) => e['id']), [list2.id]);

    final info = await rt.info11();
    print(
      'supported_nip_extensions: '
      '${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('B7'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
