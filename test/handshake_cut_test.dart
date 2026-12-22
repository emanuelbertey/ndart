// A client that cuts during the WebSocket handshake (sends
// the upgrade request, then vanishes before or while the
// relay writes the 101) must cost only its own connection:
// the write error is delivered asynchronously by dart:io,
// and unhandled it reached the WS worker's error port as
// "ws worker N error: SocketException: Write failed
// (errno = 10053) ... WsConnection.accept" with a full
// stack trace per dead client (Emanuel's live Windows
// relay, 2026-12-21), also marking the worker dead. After
// a burst of cut handshakes the relay still answers a
// fresh client.
import 'dart:io';

import 'package:ndart/relay.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

import 'ws_client.dart';

void main() {
  test('clients cutting during handshake do not kill the relay', () async {
    final dir = await Directory.systemTemp.createTemp('relay_handshake_cut');
    // Workers on: the spam came from a WS worker isolate.
    // Caps raised so every cut client reaches the handshake
    // write instead of a 429.
    final config = RelayConfig(
      wsWorkers: 2,
      totalUpgradeBurst: 100000,
      totalUpgradesPerSecond: 100000,
      maxConnectionsPerIp: 100000,
      maxConnections: 100000,
    );
    final store = SqliteStore.open('${dir.path}/relay.db', config);
    final relay = RelayNostr(store, config: config);
    await relay.listen(port: 0);
    final port = relay.port;

    // Raw clients: full upgrade request, then destroy the
    // socket without reading the 101, so the relay's
    // handshake write hits a dead peer.
    for (var i = 0; i < 100; i++) {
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
      raw.destroy();
    }
    // Let every handshake write fail (or land) and every
    // dead connection be forgotten.
    await Future<void>.delayed(const Duration(seconds: 1));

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
    expect(first[0], 'EOSE');

    await reader.ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });
}
