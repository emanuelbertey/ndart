// WS upgrade rate: the connection cap is on
// concurrent ones, not rate, and connect/close in a loop
// freed the slot instantly — one IP forced 2,036
// handshakes/s on the main thread (banco/bench_churn_ws.py).
// Now there is a per-IP bucket (burst larger than the concurrent
// cap, so filling it at once still works) and
// a global one against IP rotation.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/relay_config.dart';
import 'package:test/test.dart';

void main() {
  test('WS churn: the burst gets in, excess gives 429 and refills', () async {
    final dir = await Directory.systemTemp.createTemp('relay_churn');
    final store = SqliteStore.open('${dir.path}/relay.db');
    // Small burst to avoid 120 handshakes in the test;
    // refills 2/s to see recovery in ~0.5 s.
    final relay = RelayNostr(store, upgradeBurst: 3, upgradesPerSecond: 2);
    await relay.listen(port: 0);
    final url = 'ws://127.0.0.1:${relay.port}';
    // Connect and close frees the concurrent slot: without rate
    // this could repeat without ceiling.
    for (var i = 0; i < 3; i++) {
      final ws = await WebSocket.connect(url);
      await ws.close();
    }
    await expectLater(WebSocket.connect(url), throwsA(anything));
    // The bucket refills: after ~0.5 s it gets in again.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final ws = await WebSocket.connect(url);
    await ws.close();
    await relay.stop();
    store.close();
    await dir.delete(recursive: true);
  });

  test('global upgrade bucket from relay.toml limits: small rejects, '
      'large accepts', () async {
    // Per-IP bucket wide open, so only the configured
    // global bucket ([limits] total_upgrade_burst) binds.
    // Same IP lands on one shard owner, so the small
    // bucket is exact even with WS workers.
    Future<void> run(int totalBurst, int connects, bool lastFails) async {
      final dir = await Directory.systemTemp.createTemp('relay_churn_global');
      final config = RelayConfig(
        totalUpgradeBurst: totalBurst,
        totalUpgradesPerSecond: 1,
      );
      final store = SqliteStore.open('${dir.path}/relay.db', config);
      final relay = RelayNostr(
        store,
        config: config,
        upgradeBurst: 1000,
        upgradesPerSecond: 1000,
      );
      await relay.listen(port: 0);
      final url = 'ws://127.0.0.1:${relay.port}';
      for (var i = 0; i < connects; i++) {
        final ws = await WebSocket.connect(url);
        await ws.close();
      }
      if (lastFails) {
        await expectLater(WebSocket.connect(url), throwsA(anything));
      }
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    }

    await run(3, 3, true);
    await run(100, 10, false);
  });
}
