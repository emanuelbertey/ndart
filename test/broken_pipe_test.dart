// A subscriber that vanishes mid-broadcast (TCP RST, no
// close frame) must cost only its own connection: the
// broken-pipe write error is delivered asynchronously by
// dart:io, and unhandled it killed the whole relay during
// the 2026-12-20 Magnitude fanout (and again when the
// bench client was cut during ingest). After the cut, the
// publisher still gets its OKs and a fresh client can
// still query.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

/// One masked client text frame (RFC 6455).
Uint8List clientFrame(String text) {
  final payload = utf8.encode(text);
  final mask = [1, 2, 3, 4];
  final header = payload.length < 126
      ? [0x81, 0x80 | payload.length]
      : [0x81, 0xFE, payload.length >> 8, payload.length & 0xFF];
  return Uint8List.fromList([
    ...header,
    ...mask,
    for (var i = 0; i < payload.length; i++) payload[i] ^ mask[i & 3],
  ]);
}

void main() {
  test('subscriber cut mid-broadcast does not kill the relay', () async {
    final dir = await Directory.systemTemp.createTemp('relay_broken_pipe');
    // wsWorkers 0: the classic single isolate, where the
    // unhandled error killed the whole process (with workers
    // it killed the worker isolate and dropped its clients).
    final config = RelayConfig(
      wsWorkers: 0,
      messageBurst: 100000,
      messagesPerSecond: 100000,
    );
    final store = SqliteStore.open('${dir.path}/relay.db', config);
    final relay = RelayNostr(store, config: config);
    await relay.listen(port: 0);
    final port = relay.port;

    // Raw subscriber: handshake + REQ, then vanish with
    // unread data in flight so the kernel answers RST.
    final raw = await Socket.connect('127.0.0.1', port);
    raw.write(
      'GET / HTTP/1.1\r\n'
      'Host: 127.0.0.1:$port\r\n'
      'Upgrade: websocket\r\n'
      'Connection: Upgrade\r\n'
      'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
      'Sec-WebSocket-Version: 13\r\n'
      '\r\n',
    );
    raw.add(
      clientFrame(
        jsonEncode([
          'REQ',
          'sub',
          {
            'kinds': [1],
          },
        ]),
      ),
    );
    await raw.flush();
    // Let the subscription register, then cut hard.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    raw.destroy();

    // Publisher floods events the dead subscriber matched:
    // every broadcast writes into the broken pipe.
    final keys = NostrKeys.generate();
    final publisher = WsClient(await WebSocket.connect('ws://127.0.0.1:$port'));
    var oks = 0;
    for (var i = 0; i < 200; i++) {
      final event = Event.create(
        keys,
        kind: 1,
        content: 'x' * 4000,
        createdAt: 1700000000 + i,
      );
      publisher.send(['EVENT', event.toJson()]);
      final ok = await publisher.next();
      expect(ok[0], 'OK');
      if (ok[2] == true) oks++;
    }
    expect(oks, 200);

    // The relay is still alive for a fresh client.
    final reader = WsClient(await WebSocket.connect('ws://127.0.0.1:$port'));
    reader.send([
      'REQ',
      'q',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    final first = await reader.next();
    expect(first[0], 'EVENT');

    await publisher.ws.close();
    await reader.ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
