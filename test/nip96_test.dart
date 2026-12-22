// NIP-96 test over WebSocket: the HTTP file server
// list kind 10096 with two servers in preference
// order gets in live, replaces on edit and
// the old one does not clobber; served by author+kind with order
// intact. Client helpers: well-known, document
// parsing (with relay delegation), download/
// deletion/listing URLs and upload response with nip94_event.
// Rejections without storing or clobbering the valid: without `server`,
// `server` ws(s)/without host/with blanks/with credentials/
// with query/with fragment, exact repeated and disguised
// (trailing slash, uppercase) and tag with extra elements.
// NIP-11 declares 96. The relay is not a file
// server (deprecated in favor of B7): only the list.
import 'package:ndart/http_files.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-96: list 10096 and file server helpers', () async {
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
        'kinds': [10096],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec example ("Selecting a Server").
    final list = Event.create(
      author,
      kind: 10096,
      content: '',
      tags: [
        ['server', 'https://archivos.ejemplo.com'],
        ['server', 'https://cdn.ejemplo.com'],
      ],
      createdAt: now,
    );
    expect((await publish(cAuthor, list))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], list.id);
    expect(httpFileServers(list), [
      'https://archivos.ejemplo.com',
      'https://cdn.ejemplo.com',
    ]);

    // Edit: replaces (10096 is replaceable); the old one
    // does not clobber and another author one coexists.
    final list2 = Event.create(
      author,
      kind: 10096,
      content: '',
      tags: [
        ['server', 'https://cdn.ejemplo.com/api'],
        ['server', 'http://local.ejemplo.com:3000'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cAuthor, list2))[2], isTrue);
    expect((await cReader.next())[2]['id'], list2.id);
    final old = Event.create(
      author,
      kind: 10096,
      content: '',
      tags: [
        ['server', 'https://viejo.ejemplo.com'],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cAuthor, old))[2], isTrue);
    cReader.send(['CLOSE', 'vivo']);
    final listOther = Event.create(
      other,
      kind: 10096,
      content: '',
      tags: [
        ['server', 'https://otro.ejemplo.com'],
      ],
      createdAt: now + 11,
    );
    expect((await publish(cOther, listOther))[2], isTrue);

    var request = await reqUntilEose(cReader, 'lista', {
      'kinds': [10096],
      'authors': [author.publicKey],
    });
    expect(request.events.map((e) => e['id']), [list2.id]);
    expect(request.events.single['tags'], list2.tags);
    request = await reqUntilEose(cReader, 'todas', {
      'kinds': [10096],
    });
    expect(request.events.map((e) => e['id']).toSet(), {
      list2.id,
      listOther.id,
    });
    print('96: list 10096 live, replaces and order intact');

    // Helpers: well-known and spec document.
    expect(
      nip96WellKnownUrl('https://archivos.ejemplo.com/'),
      'https://archivos.ejemplo.com/.well-known/nostr/nip96.json',
    );
    expect(nip96WellKnownUrl('wss://archivos.ejemplo.com'), isNull);
    final server = httpFileServerFromJson({
      'api_url': 'https://archivos.ejemplo.com/api',
      'download_url': 'https://cdn.ejemplo.com',
      'supported_nips': [96, 98],
      'tos_url': 'https://archivos.ejemplo.com/tos',
      'content_types': ['image/jpeg', 'video/*'],
      'plans': {
        'free': {
          'name': 'Free Tier',
          'is_nip98_required': true,
          'max_byte_size': 10485760,
          'file_expiration': [14, 90],
        },
      },
    })!;
    expect(server.isDelegation, isFalse);
    expect(server.supportedNips, [96, 98]);
    expect(server.freePlanMaxBytes, 10485760);
    expect(server.freePlanRequiresNip98, isTrue);

    const hash =
        '719171db19525d9d08dd69cb716a18158a249b7b3b3ec4bbdec5698dca104b7b';
    // Download by download_url, deletion/listing by api_url.
    expect(
      nip96DownloadUrl(server, hash, extension: 'png'),
      'https://cdn.ejemplo.com/$hash.png',
    );
    expect(
      nip96DeletionUrl(server, hash),
      'https://archivos.ejemplo.com/api/$hash',
    );
    expect(
      nip96ListingUrl(server, page: 2, count: 20),
      'https://archivos.ejemplo.com/api?page=2&count=20',
    );
    expect(nip96DownloadUrl(server, 'no-es-hash'), isNull);
    expect(nip96DownloadUrl(server, hash, extension: 'p ng'), isNull);

    // Without download_url (or empty) it downloads from api_url.
    final simple = httpFileServerFromJson({
      'api_url': 'https://a.ejemplo.com',
      'download_url': '',
    })!;
    expect(nip96DownloadUrl(simple, hash), 'https://a.ejemplo.com/$hash');

    // Relay delegation: empty api_url and nothing else.
    final delegation = httpFileServerFromJson({
      'api_url': '',
      'delegated_to_url': 'https://archivos.ejemplo.com',
    })!;
    expect(delegation.isDelegation, isTrue);
    expect(nip96DownloadUrl(delegation, hash), isNull);
    for (final bad in [
      {'download_url': 'https://cdn.ejemplo.com'}, // without api_url
      {'api_url': 'wss://a.ejemplo.com'},
      {'api_url': ''}, // empty without delegating
      {
        'api_url': 'https://a.ejemplo.com',
        'delegated_to_url': 'https://b.ejemplo.com',
      },
      {
        'api_url': '',
        'delegated_to_url': 'https://b.ejemplo.com',
        'download_url': '',
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'supported_nips': ['96'],
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'content_types': ['image'],
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'plans': {
          'free': {'max_byte_size': -1},
        },
      },
      {
        'api_url': 'https://a.ejemplo.com',
        'plans': {
          'free': {
            'file_expiration': [14],
          },
        },
      },
    ]) {
      expect(httpFileServerFromJson(bad), isNull, reason: '$bad');
    }
    print('96: well-known, delegation and URLs OK');

    // Spec upload response and its rejections.
    final upload = nip96UploadResponseFromJson({
      'status': 'success',
      'message': 'Upload successful.',
      'nip94_event': {
        'tags': [
          ['url', 'https://archivos.ejemplo.com/api/$hash.png'],
          ['ox', hash],
          ['x', hash],
          ['m', 'image/png'],
          ['size', '123456'],
        ],
        'content': '',
      },
    })!;
    expect(upload.success, isTrue);
    expect(upload.originalHash, hash);
    expect(upload.storedHash, hash);
    expect(upload.mime, 'image/png');
    expect(upload.size, 123456);
    final error = nip96UploadResponseFromJson({
      'status': 'error',
      'message': 'no',
    })!;
    expect(error.success, isFalse);
    for (final badOne in [
      {'status': 'success', 'message': 'ok'}, // without nip94_event
      {
        'status': 'success',
        'message': 'ok',
        'nip94_event': {
          'tags': [
            ['ox', hash],
          ],
        },
      }, // without url
      {
        'status': 'success',
        'message': 'ok',
        'nip94_event': {
          'tags': [
            ['url', 'https://a.ejemplo.com/$hash.png'],
            ['ox', 'corto'],
          ],
        },
      },
      {
        'status': 'success',
        'message': 'ok',
        'nip94_event': {
          'tags': [
            ['url', 'https://a.ejemplo.com/$hash.png'],
            ['ox', hash],
            ['x', 'corto'],
          ],
        },
      },
      {'status': 'processing', 'message': '...'},
    ]) {
      expect(nip96UploadResponseFromJson(badOne), isNull, reason: '$badOne');
    }
    print('96: upload response OK');

    final invalid = <(String, List<List<String>>)>[
      ('without server', []),
      (
        'server ws',
        [
          ['server', 'wss://archivos.ejemplo.com'],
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
          ['server', 'https://archivos .ejemplo.com'],
        ],
      ),
      (
        'server con credenciales',
        [
          ['server', 'https://user:pass@archivos.ejemplo.com'],
        ],
      ),
      (
        'server con query',
        [
          ['server', 'https://archivos.ejemplo.com/?token=1'],
        ],
      ),
      (
        'server con fragmento',
        [
          ['server', 'https://archivos.ejemplo.com/#x'],
        ],
      ),
      (
        'server repetido',
        [
          ['server', 'https://archivos.ejemplo.com'],
          ['server', 'https://archivos.ejemplo.com'],
        ],
      ),
      (
        'repetido con barra final',
        [
          ['server', 'https://archivos.ejemplo.com'],
          ['server', 'https://archivos.ejemplo.com/'],
        ],
      ),
      (
        'repetido con mayúsculas',
        [
          ['server', 'https://archivos.ejemplo.com'],
          ['server', 'HTTPS://ARCHIVOS.ejemplo.com'],
        ],
      ),
      (
        'server con elemento de más',
        [
          ['server', 'https://archivos.ejemplo.com', 'extra'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(
        author,
        kind: 10096,
        content: '',
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cAuthor, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-96'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    request = await reqUntilEose(cReader, 'final', {
      'kinds': [10096],
      'authors': [author.publicKey],
    });
    expect(request.events.map((e) => e['id']), [list2.id]);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(96));
  });
}
