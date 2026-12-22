// NIP-5A test over WebSocket: static sites (nsites).
// Root kind 15128 with the spec example (path/x
// aggregate/app/server/title/description/source) live,
// named kind 35128 `blog`, copy with `a`+`A`, snapshot
// kind 5128 of the root and of the copy (with `A`), replacement
// of root and named by author+`d`, REQ by `#d`, by
// aggregate `#x` and by `#a`. The aggregate is recomputed here
// from the spec (sorted `<hash> <path>` lines, SHA-256)
// without using relay code. Rejections without storing or
// clobbering the valid manifest: `d` in root/snapshot, `d`
// absent/uppercase/long/with trailing `-`/duplicate in
// named, without `path`, relative path/without extension/with
// `..`/repeated, short/uppercase hash, `x` without aggregate
// mark/not matching/duplicate, snapshot without `x`/
// without `a`/`a` to another kind, copy only with `a` or only with
// `A`/a to itself, non-http(s)/repeated `server`, duplicate
// `title`, bare http `source`, `app` without relay/with
// non-addressable coordinate/repeated. NIP-11 declares 5A
// in extensions (not 65/66).
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

const hashIndex =
    '186ea5fd14e88fd1ac49351759e7ab906fa94892002b60bf7f5a428f28ca1c99';
const hashAbout =
    'a1b2c3d4e5f6789012345678901234567890abcdef1234567890abcdef123456';
const hashFavicon =
    'fedcba0987654321fedcba0987654321fedcba0987654321fedcba0987654321';

String added(List<List<String>> paths) {
  final lines = [for (final t in paths) '${t[2]} ${t[1]}\n']..sort();
  return sha256.convert(utf8.encode(lines.join())).toString();
}

void main() {
  test('NIP-5A: nsite manifests 15128/35128 and snapshot 5128', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final reader = await rt.connect();
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cCarla = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [15128, 35128, 5128],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    Future<Event> liveReceived(Event ev, dynamic conn) async {
      expect(
        (await publish(conn, ev))[2],
        isTrue,
        reason: 'kind ${ev.kind} ${ev.tags}',
      );
      final m = await reader.next();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    final pathsRoot = [
      ['path', '/index.html', hashIndex],
      ['path', '/about.html', hashAbout],
      ['path', '/favicon.ico', hashFavicon],
    ];
    final addedRoot = added(pathsRoot);

    // Spec root example, with the real aggregate.
    final root = await liveReceived(
      Event.create(
        ana,
        kind: 15128,
        content: '',
        createdAt: now,
        tags: [
          ...pathsRoot,
          ['x', addedRoot, 'aggregate'],
          ['app', '31990:${ana.publicKey}:my-app', 'wss://relay.example.com'],
          [
            'app',
            '32267:${ana.publicKey}:com.example.webapp',
            'wss://relay.example.com',
          ],
          ['server', 'https://blossom.example.com'],
          ['title', 'My Nostr Site'],
          ['description', 'A static website hosted on Nostr'],
          ['source', 'https://github.com/example/my-nostr-site'],
        ],
      ),
      cAna,
    );

    // Spec named example.
    final pathsBlog = [
      ['path', '/index.html', hashIndex],
      ['path', '/post.html', hashAbout],
    ];
    final blog = await liveReceived(
      Event.create(
        beto,
        kind: 35128,
        content: '',
        createdAt: now + 1,
        tags: [
          ['d', 'blog'],
          ...pathsBlog,
          ['x', added(pathsBlog), 'aggregate'],
          ['server', 'https://blossom.example.com'],
          ['title', 'My Blog'],
        ],
      ),
      cBeto,
    );

    // Copy of Ana root as Carla named, without x
    // (it is SHOULD) and with git nostr:// source.
    final coordRootAna = '15128:${ana.publicKey}:';
    final copy = await liveReceived(
      Event.create(
        carla,
        kind: 35128,
        content: '',
        createdAt: now + 2,
        tags: [
          ['d', 'copia'],
          ['path', '/index.html', hashIndex],
          ['a', coordRootAna, 'wss://relay.example.com'],
          ['A', coordRootAna],
          ['source', 'nostr://npub1ejemplo/relay.example.com/sitio'],
        ],
      ),
      cCarla,
    );

    // Root snapshot: same path, same x, one a.
    final snapshot = await liveReceived(
      Event.create(
        ana,
        kind: 5128,
        content: '',
        createdAt: now + 3,
        tags: [
          ...pathsRoot,
          ['x', addedRoot, 'aggregate'],
          ['a', coordRootAna],
          ['title', 'My Nostr Site'],
        ],
      ),
      cAna,
    );

    // Copy snapshot: a to the copy and A to the origin.
    final pathsCopy = [
      ['path', '/index.html', hashIndex],
    ];
    final snapshotCopy = await liveReceived(
      Event.create(
        carla,
        kind: 5128,
        content: '',
        createdAt: now + 4,
        tags: [
          ...pathsCopy,
          ['x', added(pathsCopy), 'aggregate'],
          ['a', '35128:${carla.publicKey}:copia'],
          ['A', coordRootAna],
        ],
      ),
      cCarla,
    );

    // Root edit replaces (15128 replaceable) and the
    // named one too (author+d).
    final pathsRoot2 = [
      ['path', '/index.html', hashAbout],
    ];
    final root2 = await liveReceived(
      Event.create(
        ana,
        kind: 15128,
        content: '',
        createdAt: now + 5,
        tags: [
          ...pathsRoot2,
          ['x', added(pathsRoot2), 'aggregate'],
        ],
      ),
      cAna,
    );
    final blog2 = await liveReceived(
      Event.create(
        beto,
        kind: 35128,
        content: '',
        createdAt: now + 6,
        tags: [
          ['d', 'blog'],
          ['path', '/index.html', hashFavicon],
        ],
      ),
      cBeto,
    );
    reader.send(['CLOSE', 'vivo']);
    print('  root/named/copy/snapshots/edits live');

    var r = await reqUntilEose(reader, 'raiz', {
      'kinds': [15128],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']), [root2.id]);
    r = await reqUntilEose(reader, 'por-d', {
      'kinds': [35128],
      '#d': ['blog'],
    });
    expect(r.events.map((e) => e['id']), [blog2.id]);
    r = await reqUntilEose(reader, 'por-x', {
      '#x': [addedRoot],
    });
    expect(r.events.map((e) => e['id']), [
      snapshot.id,
    ], reason: 'root v1 was already replaced, the snapshot remains');
    r = await reqUntilEose(reader, 'por-a', {
      '#a': [coordRootAna],
    });
    expect(r.events.map((e) => e['id']).toSet(), {copy.id, snapshot.id});
    r = await reqUntilEose(reader, 'snapshots', {
      'kinds': [5128],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      snapshot.id,
      snapshotCopy.id,
    });
    expect(root.id, isNot(root2.id));
    expect(blog.id, isNot(blog2.id));
    print('  REQ replacement, #d, aggregate #x, #a, kinds 5128');

    List<List<String>> base() => [
      ['path', '/index.html', hashIndex],
    ];
    final invalid = <(String, Event)>[];
    var t = now + 10;
    void bad(
      String name,
      int kind,
      List<List<String>> tags, {
      NostrKeys? author,
    }) {
      invalid.add((
        name,
        Event.create(
          author ?? ana,
          kind: kind,
          content: '',
          tags: tags,
          createdAt: t++,
        ),
      ));
    }

    bad('root with d', 15128, [
      ['d', 'sitio'],
      ...base(),
    ]);
    bad('snapshot with d', 5128, [
      ['d', 'v1'],
      ...base(),
      ['x', added(base()), 'aggregate'],
      ['a', coordRootAna],
    ]);
    bad('named without d', 35128, base());
    bad('d uppercase', 35128, [
      ['d', 'Blog'],
      ...base(),
    ]);
    bad('d of 14', 35128, [
      ['d', 'abcdefghijklmn'],
      ...base(),
    ]);
    bad('d termina en -', 35128, [
      ['d', 'blog-'],
      ...base(),
    ]);
    bad('d duplicado', 35128, [
      ['d', 'blog'],
      ['d', 'otro'],
      ...base(),
    ]);
    bad('without path', 15128, [
      ['title', 'Vacío'],
    ]);
    bad('path relativo', 15128, [
      ['path', 'index.html', hashIndex],
    ]);
    bad('path without extension', 15128, [
      ['path', '/blog/', hashIndex],
    ]);
    bad('path file without extension', 15128, [
      ['path', '/LICENSE', hashIndex],
    ]);
    bad('path with ..', 15128, [
      ['path', '/../index.html', hashIndex],
    ]);
    bad('path repetido', 15128, [...base(), ...base()]);
    bad('hash corto', 15128, [
      ['path', '/index.html', 'abcd'],
    ]);
    bad('hash uppercase', 15128, [
      ['path', '/index.html', hashIndex.toUpperCase()],
    ]);
    bad('x without aggregate', 15128, [
      ...base(),
      ['x', added(base())],
    ]);
    bad('x does not match', 15128, [
      ...base(),
      ['x', hashFavicon, 'aggregate'],
    ]);
    bad('x duplicado', 15128, [
      ...base(),
      ['x', added(base()), 'aggregate'],
      ['x', added(base()), 'aggregate'],
    ]);
    bad('snapshot without x', 5128, [
      ...base(),
      ['a', coordRootAna],
    ]);
    bad('snapshot without a', 5128, [
      ...base(),
      ['x', added(base()), 'aggregate'],
    ]);
    bad('snapshot a to another kind', 5128, [
      ...base(),
      ['x', added(base()), 'aggregate'],
      ['a', '30023:${ana.publicKey}:articulo'],
    ]);
    bad('copia solo a', 35128, [
      ['d', 'copia2'],
      ...base(),
      ['a', coordRootAna],
    ], author: carla);
    bad('copia solo A', 35128, [
      ['d', 'copia3'],
      ...base(),
      ['A', coordRootAna],
    ], author: carla);
    bad('copia a sí misma', 35128, [
      ['d', 'copia'],
      ...base(),
      ['a', '35128:${carla.publicKey}:copia'],
      ['A', '35128:${carla.publicKey}:copia'],
    ], author: carla);
    bad('server ftp', 15128, [
      ...base(),
      ['server', 'ftp://blossom.example.com'],
    ]);
    bad('server repetido', 15128, [
      ...base(),
      ['server', 'https://blossom.example.com'],
      ['server', 'https://blossom.example.com'],
    ]);
    bad('title duplicado', 15128, [
      ...base(),
      ['title', 'Uno'],
      ['title', 'Dos'],
    ]);
    bad('source http pelado', 15128, [
      ...base(),
      ['source', 'http://github.com/example/sitio'],
    ]);
    bad('app without relay', 15128, [
      ...base(),
      ['app', '31990:${ana.publicKey}:my-app'],
    ]);
    bad('app not addressable', 15128, [
      ...base(),
      ['app', '1:${ana.publicKey}:nota', 'wss://relay.example.com'],
    ]);
    bad('app repetido', 15128, [
      ...base(),
      ['app', '31990:${ana.publicKey}:my-app', 'wss://relay.example.com'],
      ['app', '31990:${ana.publicKey}:my-app', 'wss://otro.example.com'],
    ]);

    for (final (name, ev) in invalid) {
      final conn = ev.pubkey == carla.publicKey ? cCarla : cAna;
      final ok = await publish(conn, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-5A'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    // Nothing invalid remained nor clobbered the valid root.
    r = await reqUntilEose(reader, 'todos', {
      'kinds': [15128, 35128, 5128],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      root2.id,
      blog2.id,
      copy.id,
      snapshot.id,
      snapshotCopy.id,
    });

    final info = await rt.info11();
    print(
      'supported_nip_extensions: '
      '${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('5A'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
