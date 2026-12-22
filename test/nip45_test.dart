// NIP-45 test over WebSocket: exact COUNT by kind/author/tag,
// OR between filters without duplicating, `limit` does not trim, rejection with
// CLOSED, it is not a subscription (does not broadcast live nor use a slot)
// and NIP-11 declares 45.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('NIP-45: exact counting with COUNT', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip45_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    var q = 0;

    Future<void> publish(Event e) async {
      client.send(['EVENT', e.toJson()]);
      final ok = await client.next();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
    }

    Future<int> count(List<Map<String, dynamic>> filters) async {
      final id = 'q${q++}';
      client.send(['COUNT', id, ...filters]);
      final m = await client.next();
      print('COUNT $filters -> $m');
      expect(m[0], 'COUNT');
      expect(m[1], id);
      expect((m[2] as Map)['approximate'], isFalse);
      return (m[2] as Map)['count'] as int;
    }

    // Empty: zero, not an error.
    expect(
      await count([
        {
          'kinds': [1],
        },
      ]),
      0,
    );

    final note1 = Event.create(
      ana,
      kind: 1,
      content: 'uno',
      tags: [
        ['t', 'mate'],
      ],
    );
    final note2 = Event.create(ana, kind: 1, content: 'dos');
    final note3 = Event.create(
      beto,
      kind: 1,
      content: 'tres',
      tags: [
        ['t', 'mate'],
      ],
    );
    final reaction = Event.create(
      beto,
      kind: 7,
      content: '+',
      tags: [
        ['e', note1.id],
        ['p', ana.publicKey],
      ],
    );
    for (final e in [note1, note2, note3, reaction]) {
      await publish(e);
    }

    expect(
      await count([
        {
          'kinds': [1],
        },
      ]),
      3,
    );
    expect(
      await count([
        {
          'kinds': [7],
          '#e': [note1.id],
        },
      ]),
      1,
      reason: 'reactions to the note (typical NIP-45 case)',
    );
    expect(
      await count([
        {
          'authors': [ana.publicKey],
        },
      ]),
      2,
    );
    expect(
      await count([
        {
          '#t': ['mate'],
        },
      ]),
      2,
    );
    // OR between filters without duplicating: note1 matches both.
    expect(
      await count([
        {
          'kinds': [1],
        },
        {
          'authors': [ana.publicKey],
        },
      ]),
      3,
    );
    // limit bounds events returned in REQ, not the counted total.
    expect(
      await count([
        {
          'kinds': [1],
          'limit': 1,
        },
      ]),
      3,
    );
    expect(
      await count([
        {
          'kinds': [9999],
        },
      ]),
      0,
    );

    // Expired stuff (NIP-40) is not counted: does not even get in when publishing.
    final dead = Event.create(
      ana,
      kind: 1,
      content: 'vencida',
      tags: [
        ['expiration', '${DateTime.now().millisecondsSinceEpoch ~/ 1000 - 10}'],
      ],
    );
    client.send(['EVENT', dead.toJson()]);
    expect((await client.next())[2], isFalse);
    expect(
      await count([
        {
          'kinds': [1],
        },
      ]),
      3,
    );

    // Rejections: CLOSED with the query id, as the NIP mandates.
    client.send([
      'COUNT',
      'malo',
      {
        'kinds': ['uno'],
      },
    ]);
    final closed = await client.next();
    print('invalid COUNT -> $closed');
    expect(closed[0], 'CLOSED');
    expect(closed[1], 'malo');
    client.send([
      'COUNT',
      'muchos',
      for (var i = 0; i < 11; i++)
        {
          'kinds': [1],
        },
    ]);
    expect((await client.next())[0], 'CLOSED');

    // It is not a subscription: publishing afterwards does not push EVENT to this
    // client (the next message is its publication OK) and
    // more COUNTs than the subscription slot (20) keep working.
    for (var i = 0; i < 25; i++) {
      expect(
        await count([
          {
            'kinds': [1],
          },
        ]),
        3,
      );
    }
    await publish(Event.create(ana, kind: 1, content: 'cuatro'));
    expect(
      await count([
        {
          'kinds': [1],
        },
      ]),
      4,
    );

    // Common tag + rare rest: counting drives from the rest and
    // tests the tag by PK (sqlite_counts.dart _whereByRest);
    // the result is the same as materializing the ids.
    for (var i = 0; i < 8; i++) {
      await publish(
        Event.create(
          beto,
          kind: 1,
          content: 'mate $i',
          tags: [
            ['t', 'mate'],
          ],
        ),
      );
    }
    await publish(
      Event.create(
        ana,
        kind: 1,
        content: 'doble',
        tags: [
          ['t', 'mate'],
          ['t', 'yerba'],
        ],
      ),
    );
    expect(
      await count([
        {
          'kinds': [7],
          '#t': ['mate'],
        },
      ]),
      0,
      reason: 'empty rest with common tag',
    );
    expect(
      await count([
        {
          'authors': [ana.publicKey],
          '#t': ['mate'],
        },
      ]),
      2,
      reason: 'rare author with common tag',
    );
    expect(
      await count([
        {
          'authors': [ana.publicKey],
          '#t': ['mate', 'yerba'],
        },
      ]),
      2,
      reason: 'event with two accepted values counts once',
    );
    expect(
      await count([
        {
          'kinds': [7],
          '#t': ['mate'],
          '#p': [ana.publicKey],
        },
      ]),
      0,
      reason: 'two letters with rare rest',
    );
    expect(
      await count([
        {
          '#t': ['mate'],
        },
      ]),
      11,
      reason: 'dense control without rest',
    );

    // Several filters: each picks its side the same as alone
    // (sqlite_counts.dart _whereForFilters) and the OR does not duplicate.
    expect(
      await count([
        {
          'kinds': [7],
          '#t': ['mate'],
        },
        {
          'kinds': [7],
          '#t': ['yerba'],
        },
      ]),
      0,
      reason: 'multifilter with empty rest and common tags',
    );
    expect(
      await count([
        {
          'authors': [ana.publicKey],
          '#t': ['mate'],
        },
        {
          'authors': [ana.publicKey],
          '#t': ['yerba'],
        },
      ]),
      2,
      reason: 'multifilter rare author, without duplicating between filters',
    );
    // Search indexing is deferred up to fts_flush_seconds
    // (1 s default): flush so the search side is current.
    store.flushSearchIndex();
    expect(
      await count([
        {
          'kinds': [7],
          '#t': ['mate'],
        },
        {'search': 'mate'},
      ]),
      8,
      reason: 'multifilter mixes rare rest with FTS search',
    );

    // NIP-11 declares 45.
    final http = HttpClient();
    final request = await http.getUrl(
      Uri.parse('http://127.0.0.1:${relay.port}/'),
    );
    final response = await request.close();
    final info = jsonDecode(await utf8.decodeStream(response)) as Map;
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], containsAll([1, 9, 11, 40, 45]));
    http.close();

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
