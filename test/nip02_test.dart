// NIP-02 follow / unfollow test over WebSocket: Ana publishes
// kind 0 profile and kind 1 notes; Beto subscribes (REQ authors),
// receives history and live, publishes kind 3 following Ana;
// then new kind 3 without Ana (replaceable) + CLOSE, and Ana's next
// note no longer reaches him live. Beto's kind 3 REQ
// returns only the list without Ana.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-02: publish, subscribe and unfollow', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();

    final profile = Event.create(
      ana,
      kind: 0,
      content: jsonEncode({'name': 'ana', 'about': 'primera usuaria'}),
      createdAt: now,
    );
    final note1 = Event.create(
      ana,
      kind: 1,
      content: 'hola, soy ana',
      createdAt: now + 1,
    );
    final note2 = Event.create(
      ana,
      kind: 1,
      content: 'segunda nota de ana',
      createdAt: now + 2,
    );
    for (final e in [profile, note1, note2]) {
      expect((await publish(cAna, e))[2], isTrue);
    }

    // Beto subscribes to Ana: history until EOSE, sub stays alive.
    cBeto.send([
      'REQ',
      'sigue-a',
      {
        'authors': [ana.publicKey],
        'kinds': [0, 1],
      },
    ]);
    final history = <Map<String, dynamic>>[];
    while (true) {
      final m = await cBeto.next();
      if (m[0] == 'EOSE') break;
      expect(m[0], 'EVENT');
      expect(m[1], 'sigue-a');
      history.add((m[2] as Map).cast<String, dynamic>());
    }
    print(
      'Ana history for Beto: '
      '${history.map((e) => e['content']).toList()}',
    );
    expect(history.map((e) => e['id']), [note2.id, note1.id, profile.id]);

    // Beto follows Ana: kind 3 with p tag.
    final continues = Event.create(
      beto,
      kind: 3,
      content: '',
      tags: [
        ['p', ana.publicKey, '', 'ana'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cBeto, continues))[2], isTrue);
    var r = await reqUntilEose(cBeto, 'q-kind3', {
      'authors': [beto.publicKey],
      'kinds': [3],
    });
    expect(r.events.map((e) => e['id']), [continues.id]);
    expect((r.events.single['tags'] as List).first[1], ana.publicKey);

    // Live through the open subscription.
    final note3 = Event.create(
      ana,
      kind: 1,
      content: 'nota en vivo',
      createdAt: now + 4,
    );
    expect((await publish(cAna, note3))[2], isTrue);
    final live = await cBeto.next();
    print('live for Beto: ${live[0]} ${live[1]} ${live[2]['content']}');
    expect(live[0], 'EVENT');
    expect(live[1], 'sigue-a');
    expect(live[2]['id'], note3.id);

    // Unfollows: new kind 3 without Ana + CLOSE.
    final leaves = Event.create(beto, kind: 3, content: '', createdAt: now + 5);
    expect((await publish(cBeto, leaves))[2], isTrue);
    cBeto.send(['CLOSE', 'sigue-a']);

    final note4 = Event.create(
      ana,
      kind: 1,
      content: 'ya no me seguís',
      createdAt: now + 6,
    );
    expect((await publish(cAna, note4))[2], isTrue);

    // The note was stored, but nothing arrived live through the closed
    // sub: if it were still alive, the 'sigue-a' EVENT would be queued
    // before this new REQ's response.
    cBeto.send([
      'REQ',
      'q-notas',
      {
        'authors': [ana.publicKey],
        'kinds': [1],
      },
    ]);
    final notes = <Map<String, dynamic>>[];
    while (true) {
      final m = await cBeto.next();
      expect(
        m[1],
        isNot('sigue-a'),
        reason: 'arrived live after unfollowing: $m',
      );
      if (m[0] == 'EOSE') break;
      notes.add((m[2] as Map).cast<String, dynamic>());
    }
    cBeto.send(['CLOSE', 'q-notas']);
    print(
      'Beto received nothing live after the CLOSE; '
      'history: ${notes.map((e) => e['content']).toList()}',
    );
    expect(notes.map((e) => e['id']), contains(note4.id));
    r = await reqUntilEose(cBeto, 'q-kind3-final', {
      'authors': [beto.publicKey],
      'kinds': [3],
    });
    expect(r.events, hasLength(1));
    expect(r.events.single['id'], leaves.id);
    expect(r.events.single['tags'], isEmpty);
    print('Beto final kind 3: tags=${r.events.single['tags']} (without Ana)');
  });

  test('NIP-02: invalid shape is rejected and not stored', () async {
    final rt = await start();
    addTearDown(rt.close);
    final beto = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.connect();

    // Complete valid: relay hint + petname + historical content
    // relay read/write JSON.
    final valid = Event.create(
      beto,
      kind: 3,
      content: jsonEncode({
        'wss://relay.example.com': {'read': true, 'write': false},
      }),
      tags: [
        ['p', ana.publicKey, 'wss://relay.example.com', 'ana'],
        ['p', carla.publicKey],
      ],
      createdAt: now,
    );
    expect((await publish(c, valid))[2], isTrue);
    var r = await reqUntilEose(c, 'q-p', {
      'kinds': [3],
      '#p': [carla.publicKey],
    });
    expect(r.events.map((e) => e['id']), [valid.id]);

    final invalid = <Event>[
      // p that is not hex64 pubkey.
      Event.create(
        beto,
        kind: 3,
        content: '',
        tags: [
          ['p', 'ana'],
        ],
        createdAt: now + 1,
      ),
      // Repeated pubkey.
      Event.create(
        beto,
        kind: 3,
        content: '',
        tags: [
          ['p', ana.publicKey],
          ['p', ana.publicKey, '', 'otra vez'],
        ],
        createdAt: now + 2,
      ),
      // Relay hint that is not ws/wss.
      Event.create(
        beto,
        kind: 3,
        content: '',
        tags: [
          ['p', ana.publicKey, 'https://relay.example.com'],
        ],
        createdAt: now + 3,
      ),
      // Content that is neither empty nor relay JSON.
      Event.create(beto, kind: 3, content: 'sigo a ana', createdAt: now + 4),
      Event.create(
        beto,
        kind: 3,
        content: jsonEncode({
          'wss://relay.example.com': {'read': 'sí'},
        }),
        createdAt: now + 5,
      ),
    ];
    for (final e in invalid) {
      final ok = await publish(c, e);
      print('invalid kind 3 -> $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-02'));
    }
    // No invalid one clobbered the valid one (replaceable: it stays).
    r = await reqUntilEose(c, 'q-final', {
      'authors': [beto.publicKey],
      'kinds': [3],
    });
    expect(r.events.map((e) => e['id']), [valid.id]);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(2));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
