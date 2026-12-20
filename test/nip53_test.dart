/// NIP-53 live activities test over WebSocket: Ana
/// publishes a complete 30311 (title/summary/image/t/
/// streaming/starts/status live/counts/relays/pinned/
/// Host and Speaker participants with hex128 proof; arrives
/// live), edits it with the same `d` (replaces, does not
/// coexist) and closes it ended with recording; Beto opens
/// space 30312 and room 30313 hanging from it by `a`;
/// Carla chats 1311 tied by `a` and marks presence 10312
/// with hand 1, replacing the previous one. Queried
/// by `#a`/`#d`/`#p`/`#t`. Rejections without storing: without/double
/// `d`, broken status, ends before starts, broken count or
/// current greater than total, empty/broken/repeated relays,
/// broken/repeated pinned, participant without role/with broken
/// hint/broken proof/repeated, non-URL image/streaming,
/// 1311 without `a`/with `a` to another kind/empty, 10312 without `a`/
/// broken hand, 30313 with `a` that is not 30312; NIP-11
/// declares 53 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-53: live, space/room, chat, presence and filters', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cCarla = await rt.connect();
    final cReader = await rt.connect();
    final coordLive = '30311:${ana.publicKey}:charla-1';

    cReader.send([
      'REQ',
      'vivos',
      {
        'kinds': [30311]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Complete 30311 live.
    final live = Event.create(ana,
        kind: 30311,
        content: '',
        tags: [
          ['d', 'charla-1'],
          ['title', 'Charla de relay'],
          ['summary', 'Cómo anda ndart'],
          ['image', 'https://example.com/portada.jpg'],
          ['t', 'nostr'],
          ['streaming', 'https://example.com/vivo.m3u8'],
          ['starts', '$now'],
          ['status', 'live'],
          ['current_participants', '3'],
          ['total_participants', '10'],
          ['relays', 'wss://relay.example.com', 'ws://127.0.0.1:7777'],
          ['pinned', 'a' * 64],
          ['p', ana.publicKey, '', 'Host'],
          [
            'p',
            beto.publicKey,
            'wss://relay.example.com',
            'Speaker',
            'b' * 128
          ],
          ['p', carla.publicKey, '', 'Participant'],
        ],
        createdAt: now);
    expect((await publish(cAna, live))[2], isTrue);
    final liveReceived = await cReader.next();
    expect(liveReceived[0], 'EVENT');
    expect(liveReceived[2]['id'], live.id);
    print('live 30311: ${liveReceived[2]['tags']}');
    cReader.send(['CLOSE', 'vivos']);

    // 2) Edit with same d: replaces; ended closing.
    final close = Event.create(ana,
        kind: 30311,
        content: '',
        tags: [
          ['d', 'charla-1'],
          ['title', 'Charla de relay'],
          ['t', 'nostr'],
          ['recording', 'https://example.com/grabacion.mp4'],
          ['starts', '$now'],
          ['ends', '${now + 3600}'],
          ['status', 'ended'],
          ['p', ana.publicKey, '', 'Host'],
        ],
        createdAt: now + 10);
    expect((await publish(cAna, close))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [30311],
      '#d': ['charla-1']
    });
    expect(r.events.map((e) => e['id']).toSet(), {close.id});
    print('replacement by d: only the closing remains');

    // 3) Space 30312 + room 30313 hanging by a.
    final space = Event.create(beto,
        kind: 30312,
        content: '',
        tags: [
          ['d', 'sala-general'],
          ['room', 'Sala general'],
          ['summary', 'Para charlar'],
          ['status', 'open'],
          ['service', 'https://meet.example.com'],
          ['endpoint', 'wss://meet.example.com/ws'],
          ['relays', 'wss://relay.example.com'],
          ['p', beto.publicKey, '', 'Owner'],
          ['p', ana.publicKey, '', 'Moderator'],
        ],
        createdAt: now + 20);
    expect((await publish(cBeto, space))[2], isTrue);
    final room = Event.create(beto,
        kind: 30313,
        content: '',
        tags: [
          ['d', 'mesa-1'],
          [
            'a',
            '30312:${beto.publicKey}:sala-general',
            'wss://relay.example.com',
            'root'
          ],
          ['title', 'Mesa 1'],
          ['status', 'open'],
          ['starts', '${now + 20}'],
          ['p', beto.publicKey, '', 'Host'],
          ['p', carla.publicKey, '', 'Speaker'],
        ],
        createdAt: now + 21);
    expect((await publish(cBeto, room))[2], isTrue);

    // 4) Chat 1311 tied by a + presence 10312 replacing.
    final chat = Event.create(carla,
        kind: 1311,
        content: '¡Buenas! Llego justo',
        tags: [
          ['a', coordLive, 'wss://relay.example.com'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 30);
    expect((await publish(cCarla, chat))[2], isTrue);
    final presence1 = Event.create(carla,
        kind: 10312,
        content: '',
        tags: [
          [
            'a',
            '30312:${beto.publicKey}:sala-general',
            'wss://relay.example.com',
            'root'
          ],
          ['hand', '0'],
        ],
        createdAt: now + 31);
    expect((await publish(cCarla, presence1))[2], isTrue);
    final presence2 = Event.create(carla,
        kind: 10312,
        content: '',
        tags: [
          ['a', '30312:${beto.publicKey}:sala-general'],
          ['hand', '1'],
          ['muted', '0'],
          ['onstage', '1'],
        ],
        createdAt: now + 32);
    expect((await publish(cCarla, presence2))[2], isTrue);
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [10312],
      'authors': [carla.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {presence2.id});
    print('presence 10312 replaces: only hand=1');

    // 5) #a/#p/#t filters.
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [1311],
      '#a': [coordLive]
    });
    expect(r.events.map((e) => e['id']).toSet(), {chat.id});
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [30312, 30313],
      '#p': [carla.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {room.id});
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [30311],
      '#t': ['nostr']
    });
    expect(r.events.map((e) => e['id']).toSet(), {close.id});
    print('#a/#p/#t filters: OK');

    // 6) Rejections: invalid shape is not stored.
    List<List<String>> base() => [
          ['d', 'rota'],
          ['title', 'Rota'],
          ['status', 'planned'],
          ['starts', '$now'],
          ['p', ana.publicKey, '', 'Host'],
        ];
    List<List<String>> withoutTag(String name) => [
          for (final t in base())
            if (t[0] != name) t
        ];
    List<List<String>> withTag(List<String> tag) => [...base(), tag];
    List<List<String>> changing(String name, List<String> tag) => [
          for (final t in base())
            if (t[0] == name) tag else t
        ];

    final invalid = <(String, int, String, List<List<String>>)>[
      ('without d', 30311, '', withoutTag('d')),
      ('d doble', 30311, '', withTag(['d', 'otra'])),
      ('d empty', 30311, '', changing('d', ['d', ''])),
      ('status broken', 30311, '', changing('status', ['status', 'abierto'])),
      (
        'status open en 30311',
        30311,
        '',
        changing('status', ['status', 'open'])
      ),
      ('ends before starts', 30311, '', withTag(['ends', '${now - 10}'])),
      (
        'starts no numérico',
        30311,
        '',
        changing('starts', ['starts', 'mañana'])
      ),
      ('broken count', 30311, '', withTag(['current_participants', '-1'])),
      (
        'actual supera total',
        30311,
        '',
        [
          ...withTag(['current_participants', '11']),
          ['total_participants', '10'],
        ]
      ),
      ('relays empty', 30311, '', withTag(['relays'])),
      ('relays broken', 30311, '', withTag(['relays', 'https://relay.example.com'])),
      (
        'relays repetido',
        30311,
        '',
        withTag(['relays', 'wss://relay.example.com', 'wss://relay.example.com'])
      ),
      ('pinned broken', 30311, '', withTag(['pinned', 'xyz'])),
      (
        'pinned repetido',
        30311,
        '',
        [
          ...withTag(['pinned', 'c' * 64]),
          ['pinned', 'c' * 64],
        ]
      ),
      (
        'participante sin rol',
        30311,
        '',
        withTag(['p', beto.publicKey, 'wss://relay.example.com'])
      ),
      (
        'participante hint roto',
        30311,
        '',
        withTag(['p', beto.publicKey, 'https://relay.example.com', 'Speaker'])
      ),
      (
        'participante prueba rota',
        30311,
        '',
        withTag(['p', beto.publicKey, '', 'Speaker', 'xyz'])
      ),
      (
        'participante repetido',
        30311,
        '',
        withTag(['p', ana.publicKey, '', 'Speaker'])
      ),
      ('image not a URL', 30311, '', withTag(['image', 'portada.jpg'])),
      ('streaming not a URL', 30311, '', withTag(['streaming', 'vivo'])),
      ('title duplicado', 30311, '', withTag(['title', 'Otro'])),
      (
        'chat sin a',
        1311,
        'hola',
        [
          ['p', ana.publicKey]
        ]
      ),
      (
        'chat a a otro kind',
        1311,
        'hola',
        [
          ['a', '30023:${ana.publicKey}:articulo']
        ]
      ),
      (
        'chat vacío',
        1311,
        '  ',
        [
          ['a', coordLive]
        ]
      ),
      (
        'chat a doble',
        1311,
        'hola',
        [
          ['a', coordLive],
          ['a', coordLive],
        ]
      ),
      (
        'presencia sin a',
        10312,
        '',
        [
          ['hand', '1']
        ]
      ),
      (
        'presencia hand roto',
        10312,
        '',
        [
          ['a', '30312:${beto.publicKey}:sala-general'],
          ['hand', 'sí'],
        ]
      ),
      (
        'sala a que no es espacio',
        30313,
        '',
        [
          ['d', 'mesa-rota'],
          ['a', coordLive],
          ['status', 'open'],
        ]
      ),
      (
        'espacio sin d',
        30312,
        '',
        [
          ['room', 'Sin identidad'],
          ['status', 'open'],
        ]
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: now + 100 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-53'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [30311, 30312, 30313, 1311, 10312]
    });
    expect(r.events.map((e) => e['id']).toSet(),
        {close.id, space.id, room.id, chat.id, presence2.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(53));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
