// The AUTH challenge is per connection and reused: every request that
// requires auth (REQ/COUNT kinds[1059]) re-sends the same one, it does not
// generate a new one or clobber the one the client is already signing
// (banco/bench_desafio_auth.py). Another connection gets a different one.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('AUTH challenge stable per connection', () async {
    final dir = await Directory.systemTemp.createTemp('relay_desafio_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    final ws = await WebSocket.connect(url);
    final client = WsClient(ws);

    Future<String> requestChallenge(List<dynamic> message) async {
      client.send(message);
      final auth = await client.next();
      expect(auth[0], 'AUTH', reason: '$auth');
      final closed = await client.next();
      expect(closed[0], 'CLOSED', reason: '$closed');
      return auth[1] as String;
    }

    final first = await requestChallenge([
      'REQ',
      'dm',
      {
        'kinds': [1059],
      },
    ]);
    expect(first.length, 64);
    // COUNT and another REQ requiring auth re-send the same one.
    expect(
      await requestChallenge([
        'COUNT',
        'c1',
        {
          'kinds': [1059],
        },
      ]),
      first,
    );
    expect(
      await requestChallenge([
        'REQ',
        'dm2',
        {
          'kinds': [4],
        },
      ]),
      first,
    );

    // Signing with the first challenge still authenticates.
    final ana = NostrKeys.generate();
    client.send([
      'AUTH',
      Event.create(
        ana,
        kind: 22242,
        content: '',
        tags: [
          ['relay', 'ws://127.0.0.1'],
          ['challenge', first],
        ],
      ).toJson(),
    ]);
    final ok = await client.next();
    expect(ok[0], 'OK', reason: '$ok');
    expect(ok[2], isTrue, reason: '$ok');

    // Another connection: different challenge.
    final ws2 = await WebSocket.connect(url);
    final client2 = WsClient(ws2);
    client2.send([
      'REQ',
      'dm',
      {
        'kinds': [1059],
      },
    ]);
    final other = await client2.next();
    expect(other[0], 'AUTH', reason: '$other');
    expect(other[1], isNot(first));
    await client2.next(); // CLOSED

    await ws.close();
    await ws2.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
