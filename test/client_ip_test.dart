/// Behind local Caddy every visitor arrived as
/// 127.0.0.1 and shared the per-IP cap (429 for visitor
/// 101). clientIp takes the real IP from X-Forwarded-For only
/// when whoever connects is loopback, and from the chain the
/// last entry, the one the proxy added.
library;

import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/client_ip.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

void main() {
  test('local proxy: the real IP from X-Forwarded-For is used', () {
    expect(clientIp('127.0.0.1', '203.0.113.7'), '203.0.113.7');
    expect(clientIp('::1', '2001:db8::1'), '2001:db8::1');
  });

  test('chain: the last entry wins, the proxy one', () {
    // The client made up 198.51.100.9; Caddy added the real one.
    expect(clientIp('127.0.0.1', '198.51.100.9, 203.0.113.7'), '203.0.113.7');
  });

  test('direct client cannot forge its IP', () {
    expect(clientIp('203.0.113.7', '198.51.100.9'), '203.0.113.7');
  });

  test('no header or garbage header: the TCP IP remains', () {
    expect(clientIp('127.0.0.1', null), '127.0.0.1');
    expect(clientIp('127.0.0.1', ''), '127.0.0.1');
    expect(clientIp('127.0.0.1', 'no-es-una-ip'), '127.0.0.1');
    expect(clientIp(null, '203.0.113.7'), '');
  });

  test('relay behind proxy: the per-IP cap is per visitor', () async {
    final dir = await Directory.systemTemp.createTemp('client_ip');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(
      store,
      connectionsPerIpCap: 1,
      verificationWorkers: 1,
      verificationQueueCap: 16,
    );
    await relay.listen(port: 0);
    addTearDown(() async {
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    });
    Future<WebSocket> connect(String realIp) => WebSocket.connect(
      'ws://127.0.0.1:${relay.port}',
      headers: {'x-forwarded-for': realIp},
    );
    // Two distinct visitors behind the same local proxy:
    // before, the second bounced 429 for sharing 127.0.0.1.
    final a = await connect('203.0.113.7');
    final b = await connect('203.0.113.8');
    // The same visitor does hit its own cap of 1.
    await expectLater(connect('203.0.113.7'), throwsA(anything));
    await a.close();
    await b.close();
  });
}
