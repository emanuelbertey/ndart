// NIP-50 test over WebSocket: `search` filters by content
// (all terms, case-insensitive), sorts by relevance,
// combines with kinds/author, live broadcast respects the search,
// mistyped search gives CLOSED and NIP-11 declares 50.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('NIP-50: content search', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip50_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);
    final ana = NostrKeys.generate();
    var q = 0;

    Future<void> publish(Event e) async {
      client.send(['EVENT', e.toJson()]);
      final ok = await client.next();
      expect(ok[2], isTrue, reason: '$ok');
    }

    Future<List<String>> search(Map<String, dynamic> filter) async {
      final id = 's${q++}';
      client.send(['REQ', id, filter]);
      final contents = <String>[];
      while (true) {
        final m = await client.next();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT', reason: '$m');
        contents.add((m[2] as Map)['content'] as String);
      }
      client.send(['CLOSE', id]);
      print('REQ $filter -> $contents');
      return contents;
    }

    // Explicit createdAt: at equal relevance the newest wins,
    // without depending on the second the test runs in.
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final note = Event.create(
      ana,
      kind: 1,
      content: 'el mate amargo',
      createdAt: now - 30,
    );
    await publish(note);
    await publish(
      Event.create(
        ana,
        kind: 1,
        content: 'mate mate mate',
        createdAt: now - 20,
      ),
    );
    await publish(
      Event.create(
        ana,
        kind: 1,
        content: 'café con leche',
        createdAt: now - 10,
      ),
    );
    // Valid NIP-25 reaction (e/p) whose content is also searched.
    await publish(
      Event.create(
        ana,
        kind: 7,
        content: 'mate',
        tags: [
          ['e', note.id],
          ['p', ana.publicKey],
          ['k', '1'],
        ],
        createdAt: now,
      ),
    );

    // Relevance: more occurrences first; kind 7 also gets in.
    expect(await search({'search': 'MATE'}), [
      'mate mate mate',
      'mate',
      'el mate amargo',
    ]);
    // All terms (AND), case-insensitive.
    expect(await search({'search': 'mate amargo'}), ['el mate amargo']);
    // Combines with kinds and unknown extension ignored.
    expect(
      await search({
        'kinds': [1],
        'search': 'include:spam mate',
      }),
      ['mate mate mate', 'el mate amargo'],
    );
    expect(await search({'search': 'inexistente'}), isEmpty);
    // LIKE wildcards are literal, not pattern.
    expect(await search({'search': '%'}), isEmpty);

    // Mistyped search: CLOSED, does not blow up.
    client.send([
      'REQ',
      'malo',
      {'search': 42},
    ]);
    final closed = await client.next();
    expect(closed[0], 'CLOSED');

    // Live broadcast: only what matches the search.
    client.send([
      'REQ',
      'vivo',
      {'search': 'tereré'},
    ]);
    expect((await client.next())[0], 'EOSE');
    await publish(Event.create(ana, kind: 1, content: 'sin eso'));
    final withThat = Event.create(ana, kind: 1, content: 'tereré frío');
    await publish(withThat);
    final broadcast = await client.next();
    expect(broadcast[0], 'EVENT');
    expect((broadcast[2] as Map)['id'], withThat.id);

    final http = HttpClient();
    final request = await http.get('127.0.0.1', relay.port, '/');
    final response = await request.close();
    final info = jsonDecode(await response.transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(50));

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
