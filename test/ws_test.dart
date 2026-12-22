// First WS test: starts the relay on an ephemeral port, publishes a
// signed event over WebSocket, requests it with REQ, verifies EVENT+EOSE
// and that it persists in SQLite reopening the database.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/keys.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('publish over WS, read with REQ and persist in SQLite', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nostr_test');
    final pathDb = '${dir.path}/relay.db';
    var store = SqliteStore.open(pathDb);
    var relay = RelayNostr(store);
    await relay.listen(port: 0); // ephemeral
    final port = relay.port;
    print('test relay at ws://127.0.0.1:$port  sqlite=$pathDb');

    final keys = NostrKeys.generate();
    final event = Event.create(
      keys,
      kind: 1,
      content: 'hola desde el primer test WS',
      tags: [
        ['t', 'test'],
      ],
    );
    expect(event.validate(), isNull, reason: 'valid BIP-340 signature');

    final ws = await WebSocket.connect('ws://127.0.0.1:$port');
    final client = WsClient(ws);

    // Publish.
    client.send(['EVENT', event.toJson()]);
    final ok = await client.next();
    print('response to EVENT: $ok');
    expect(ok[0], 'OK');
    expect(ok[1], event.id);
    expect(ok[2], isTrue);

    // Event with broken signature: rejected.
    final broken = Event(
      id: event.id,
      pubkey: event.pubkey,
      createdAt: event.createdAt,
      kind: 1,
      tags: const [],
      content: 'contenido cambiado sin refirmar',
      sig: event.sig,
    );
    client.send(['EVENT', broken.toJson()]);
    final okBroken = await client.next();
    print('response to broken EVENT: $okBroken');
    expect(okBroken[0], 'OK');
    expect(okBroken[2], isFalse);

    // Request with REQ by author.
    client.send([
      'REQ',
      'sub1',
      {
        'authors': [keys.publicKey],
        'kinds': [1],
      },
    ]);
    final received = await client.next();
    print('response to REQ: ${received[0]} ${received[1]}');
    expect(received[0], 'EVENT');
    expect(received[1], 'sub1');
    expect((received[2] as Map)['id'], event.id);
    expect((received[2] as Map)['content'], 'hola desde el primer test WS');
    final eose = await client.next();
    print('REQ close: $eose');
    expect(eose, ['EOSE', 'sub1']); // complete: without hint (0c7ef95)

    await ws.close();
    await relay.stop();
    store.close();

    // Persistence: reopen SQLite and the event remains.
    store = SqliteStore.open(pathDb);
    expect(store.totalCount, 1);
    relay = RelayNostr(store);
    await relay.listen(port: 0);
    final ws2 = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
    final client2 = WsClient(ws2);
    client2.send([
      'REQ',
      'sub2',
      {
        '#t': ['test'],
      },
    ]);
    final afterReopen = await client2.next();
    print(
      'after reopening SQLite: ${afterReopen[0]} '
      '${(afterReopen[2] as Map)['content']}',
    );
    expect((afterReopen[2] as Map)['id'], event.id);
    expect(await client2.next(), ['EOSE', 'sub2']);

    await ws2.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
