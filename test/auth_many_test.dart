/// Cap on authenticated pubkeys per connection (NIP-42): the
/// challenge is reused and without a cap one connection authenticated new
/// keys at 20/s forever, and every REQ paid to sort/join
/// that set and an IN with 2 parameters per pubkey
/// (banco/bench_auth_muchas.py: 40 accepted in 99 ms).
/// maxAuthenticatedPerConnection get in, the next one is rejected
/// and re-authenticating an already authenticated one still works.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/limits.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

Event auth(NostrKeys keys, String challenge) =>
    Event.create(keys, kind: 22242, content: '', tags: [
      ['relay', 'ws://127.0.0.1'],
      ['challenge', challenge],
    ]);

void main() {
  test('AUTH: pubkey cap per connection', () async {
    final dir = await Directory.systemTemp.createTemp('relay_auth_many');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client = WsClient(ws);

    client.send([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    final challenge = (await client.next())[1] as String;
    expect((await client.next())[0], 'CLOSED');

    final keys = [
      for (var i = 0; i <= maxAuthenticatedPerConnection; i++)
        NostrKeys.generate()
    ];
    for (var i = 0; i < maxAuthenticatedPerConnection; i++) {
      client.send(['AUTH', auth(keys[i], challenge).toJson()]);
      final ok = await client.next();
      expect(ok[2], isTrue, reason: 'AUTH $i: $ok');
    }
    // The next new key does not get in.
    client.send([
      'AUTH',
      auth(keys[maxAuthenticatedPerConnection], challenge).toJson()
    ]);
    final ok = await client.next();
    print('extra AUTH -> $ok');
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('$maxAuthenticatedPerConnection'));
    // Re-authenticating an already authenticated one uses no slot.
    client.send(['AUTH', auth(keys.first, challenge).toJson()]);
    expect((await client.next())[2], isTrue);
    // And the connection keeps serving authenticated requests.
    client.send([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    expect((await client.next())[0], 'EOSE');

    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
