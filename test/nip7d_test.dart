// NIP-7D test over WebSocket: forum threads kind 11.
// Spec example (title + content) live, thread without
// title (it is SHOULD, gets in anyway), thread with `t` hashtag and
// `p` mention, NIP-22 kind 1111 replies with root
// `E`/`K=11`/`P` and parent equal to the root, nested
// reply over another comment (parent k=1111, root stays
// the thread), REQ by `kinds: [11]`, by `#E` (whole thread)
// and by `#t`. Rejections without storing: empty/blank content,
// duplicate / empty / blank title / with newline / with
// control / with extra elements / without value. A kind 1
// with multiline title is untouched by this validator.
// NIP-11 declares 7D in extensions (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-7D: forum threads kind 11', () async {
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
        'kinds': [11, 1111],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    Future<Event> liveReceived(Event ev, dynamic conn) async {
      expect((await publish(conn, ev))[2], isTrue, reason: ev.content);
      final m = await reader.next();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Spec example.
    final thread = await liveReceived(
      Event.create(
        ana,
        kind: 11,
        content: 'Good morning',
        tags: [
          ['title', 'GM'],
        ],
        createdAt: now,
      ),
      cAna,
    );

    // Without title: SHOULD, not MUST, gets in anyway.
    final withoutTitle = await liveReceived(
      Event.create(
        beto,
        kind: 11,
        content: '¿Alguien probó el relay nuevo?',
        tags: [],
        createdAt: now + 1,
      ),
      cBeto,
    );

    // With hashtag and mention.
    final withTags = await liveReceived(
      Event.create(
        ana,
        kind: 11,
        content: 'Beto, contá cómo te fue con el foro.',
        tags: [
          ['title', 'Experiencias con el foro'],
          ['t', 'nostr'],
          ['p', beto.publicKey],
        ],
        createdAt: now + 2,
      ),
      cAna,
    );

    // First-level reply: root = parent = the thread.
    List<List<String>> scope(
      Event root,
      NostrKeys authorRoot, {
      Event? parent,
      NostrKeys? authorParent,
    }) => [
      ['E', root.id, 'wss://relay.example', authorRoot.publicKey],
      ['K', '11'],
      ['P', authorRoot.publicKey],
      [
        'e',
        (parent ?? root).id,
        'wss://relay.example',
        (authorParent ?? authorRoot).publicKey,
      ],
      ['k', parent == null ? '11' : '1111'],
      ['p', (authorParent ?? authorRoot).publicKey],
    ];

    final response = await liveReceived(
      Event.create(
        beto,
        kind: 1111,
        content: 'Cool beans',
        tags: scope(thread, ana),
        createdAt: now + 3,
      ),
      cBeto,
    );

    // Nested: parent is the previous comment, root the thread.
    final nested = await liveReceived(
      Event.create(
        carla,
        kind: 1111,
        content: 'Totalmente de acuerdo.',
        tags: scope(thread, ana, parent: response, authorParent: beto),
        createdAt: now + 4,
      ),
      cCarla,
    );
    reader.send(['CLOSE', 'vivo']);

    // Thread list and whole thread by #E.
    var r = await reqUntilEose(reader, 'hilos', {
      'kinds': [11],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      thread.id,
      withoutTitle.id,
      withTags.id,
    });
    r = await reqUntilEose(reader, 'hilo-gm', {
      'kinds': [1111],
      '#E': [thread.id],
    });
    expect(r.events.map((e) => e['id']).toSet(), {response.id, nested.id});
    r = await reqUntilEose(reader, 'por-t', {
      'kinds': [11],
      '#t': ['nostr'],
    });
    expect(r.events.map((e) => e['id']), [withTags.id]);

    final invalid = <(String, Event)>[];
    var t = now + 10;
    void bad(
      String name,
      List<List<String>> tags, {
      String content = 'texto del hilo',
    }) {
      invalid.add((
        name,
        Event.create(
          ana,
          kind: 11,
          content: content,
          tags: tags,
          createdAt: t++,
        ),
      ));
    }

    bad('content vacío', [
      ['title', 'GM'],
    ], content: '');
    bad('content blanco', [
      ['title', 'GM'],
    ], content: '  \n ');
    bad('title duplicado', [
      ['title', 'Uno'],
      ['title', 'Dos'],
    ]);
    bad('title empty', [
      ['title', ''],
    ]);
    bad('title blanco', [
      ['title', '   '],
    ]);
    bad('title with line break', [
      ['title', 'Primera\nsegunda'],
    ]);
    bad('title with control', [
      ['title', 'Con\x01control'],
    ]);
    bad('title with extra elements', [
      ['title', 'GM', 'extra'],
    ]);
    bad('title without value', [
      ['title'],
    ]);

    for (final (name, ev) in invalid) {
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-7D'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    // The multiline title of another kind is not 7D business.
    final note = Event.create(
      ana,
      kind: 1,
      content: 'Nota común.',
      tags: [
        ['title', 'Primera\nsegunda'],
      ],
      createdAt: now + 30,
    );
    expect((await publish(cAna, note))[2], isTrue);

    // Only the valid threads remained.
    r = await reqUntilEose(reader, 'todos', {
      'kinds': [11],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      thread.id,
      withoutTitle.id,
      withTags.id,
    });

    final info = await rt.info11();
    print(
      'supported_nip_extensions: '
      '${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('7D'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
