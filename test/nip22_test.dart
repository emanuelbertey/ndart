// NIP-22 comments test over WebSocket: first-level comment
// on kind 30023 article (root A/K/P = parent a/k/p),
// reply to that comment (root A, parent e/k=1111/p), comment
// on external URL (I/K=web = i/k, without author), live broadcast
// by `#A`, REQ `#A` (whole thread), `#e` (direct replies) and
// `#I`, and rejections without storing (without root, without K/k, kind 1, K not
// matching the coordinate, P not the author, parent
// distinct from root without being 1111, external with numeric K, empty).
// NIP-11 declares 22.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-22: kind 1111 comments root/parent', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final reader = await rt.connect();

    final article = Event.create(
      ana,
      kind: 30023,
      content: '# Mate',
      tags: [
        ['d', 'mate'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, article))[2], isTrue);
    final coord = '30023:${ana.publicKey}:mate';

    // Reader subscribed to the article thread by root #A: stays alive.
    reader.send([
      'REQ',
      'hilo',
      {
        'kinds': [1111],
        '#A': [coord],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    // First level: root and parent are the article.
    final first = Event.create(
      beto,
      kind: 1111,
      content: 'buen artículo',
      tags: [
        ['A', coord],
        ['K', '30023'],
        ['P', ana.publicKey],
        ['a', coord],
        ['k', '30023'],
        ['p', ana.publicKey],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, first))[2], isTrue);
    final live = await reader.next();
    print('live #A: ${live[0]} ${live[2]['content']}');
    expect(live[2]['id'], first.id);

    // Reply: root is still the article, parent is the comment.
    final response = Event.create(
      carla,
      kind: 1111,
      content: 'coincido',
      tags: [
        ['A', coord],
        ['K', '30023'],
        ['P', ana.publicKey],
        ['e', first.id, '', beto.publicKey],
        ['k', '1111'],
        ['p', beto.publicKey],
      ],
      createdAt: now + 2,
    );
    expect((await publish(await rt.connect(), response))[2], isTrue);
    expect((await reader.next())[2]['id'], response.id);
    reader.send(['CLOSE', 'hilo']);

    // External: URL with I/K=web = i/k, without P/p.
    final external = Event.create(
      beto,
      kind: 1111,
      content: 'qué buena página',
      tags: [
        ['I', 'https://ejemplo.test/mate'],
        ['K', 'web'],
        ['i', 'https://ejemplo.test/mate'],
        ['k', 'web'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cBeto, external))[2], isTrue);

    // REQ #A brings the whole thread; #e only the direct reply;
    // #I the external one.
    var r = await reqUntilEose(reader, 'q-a', {
      'kinds': [1111],
      '#A': [coord],
    });
    print('thread #A: ${r.events.map((e) => e['content']).toList()}');
    expect(r.events.map((e) => e['id']).toSet(), {first.id, response.id});
    r = await reqUntilEose(reader, 'q-e', {
      'kinds': [1111],
      '#e': [first.id],
    });
    expect(r.events.map((e) => e['id']), [response.id]);
    r = await reqUntilEose(reader, 'q-i', {
      'kinds': [1111],
      '#I': ['https://ejemplo.test/mate'],
    });
    expect(r.events.map((e) => e['id']), [external.id]);

    // Rejections: not stored (OK false invalid ... NIP-22).
    List<List<String>> base() => [
      ['A', coord],
      ['K', '30023'],
      ['P', ana.publicKey],
      ['a', coord],
      ['k', '30023'],
      ['p', ana.publicKey],
    ];
    final brokenOnes = <Event>[
      // Without root (only parent).
      Event.create(
        beto,
        kind: 1111,
        content: 'x',
        tags: [
          ['a', coord],
          ['k', '30023'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 4,
      ),
      // Without K.
      Event.create(
        beto,
        kind: 1111,
        content: 'x',
        tags: base()..removeWhere((t) => t[0] == 'K'),
        createdAt: now + 5,
      ),
      // Commenting a kind 1 note: forbidden, goes by NIP-10.
      Event.create(
        beto,
        kind: 1111,
        content: 'x',
        tags: [
          ['E', article.id, '', ana.publicKey],
          ['K', '1'],
          ['P', ana.publicKey],
          ['e', article.id, '', ana.publicKey],
          ['k', '1'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 6,
      ),
      // K does not match the coordinate kind.
      Event.create(
        beto,
        kind: 1111,
        content: 'x',
        tags: base()..[1] = ['K', '30024'],
        createdAt: now + 7,
      ),
      // P is not the coordinate author.
      Event.create(
        beto,
        kind: 1111,
        content: 'x',
        tags: base()..[2] = ['P', carla.publicKey],
        createdAt: now + 8,
      ),
      // Parent distinct from root and not another comment.
      Event.create(
        beto,
        kind: 1111,
        content: 'x',
        tags: [
          ['A', coord],
          ['K', '30023'],
          ['P', ana.publicKey],
          ['e', article.id, '', ana.publicKey],
          ['k', '30023'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 9,
      ),
      // External with numeric K instead of the NIP-73 type.
      Event.create(
        beto,
        kind: 1111,
        content: 'x',
        tags: [
          ['I', 'https://ejemplo.test/mate'],
          ['K', '1063'],
          ['i', 'https://ejemplo.test/mate'],
          ['k', '1063'],
        ],
        createdAt: now + 10,
      ),
      // Without content.
      Event.create(
        beto,
        kind: 1111,
        content: '',
        tags: base(),
        createdAt: now + 11,
      ),
    ];
    for (final broken in brokenOnes) {
      final ok = await publish(cBeto, broken);
      print('rejected: $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-22'));
    }
    r = await reqUntilEose(reader, 'q-todos', {
      'kinds': [1111],
    });
    expect(
      r.events,
      hasLength(3),
      reason: 'only the 3 valid comments were stored',
    );

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(22));
  });
}
