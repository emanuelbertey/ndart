/// Session statistics records: every interval one record
/// (total events, added since the previous record,
/// distinct connected IPs) is kept in memory. Nothing is
/// printed and nothing is written to disk; a failing
/// counter skips the record.
library;

import 'dart:io';

import 'package:ndart/console_stats.dart';
import 'package:ndart/event.dart';
import 'package:ndart/identity.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/session_stats.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

void main() {
  test('report records total, added and distinct IPs', () {
    var total = 100;
    var ips = 3;
    final session = SessionStats();
    final stats = ConsoleStats(
      stats: session,
      totalEvents: () => total,
      distinctConnectedIps: () => ips,
      connections: () => 5,
    );
    stats.start();
    total = 263;
    var record = stats.report()!;
    expect(record.totalEvents, 263);
    expect(record.addedEvents, 163);
    expect(record.distinctIps, 3);
    expect(record.connections, 5);
    // No clients and no new events: still recorded.
    ips = 0;
    record = stats.report()!;
    expect(record.addedEvents, 0);
    expect(record.distinctIps, 0);
    // Deletions shrink the total; added never goes negative.
    total = 260;
    expect(stats.report()!.addedEvents, 0);
    stats.stop();
    expect(session.records, hasLength(3));
  });

  test('a failing counter skips the record, nothing throws', () {
    final session = SessionStats();
    final stats = ConsoleStats(
      stats: session,
      totalEvents: () => throw StateError('db gone'),
      distinctConnectedIps: () => 1,
      connections: () => 1,
    );
    stats.start();
    expect(stats.report(), isNull);
    stats.stop();
    expect(session.records, isEmpty);
  });

  test('relay records on its interval, prints nothing, real clients', () async {
    final dir = await Directory.systemTemp.createTemp('stats_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final identity = RelayIdentity.loadOrCreate('${dir.path}/id.key');
    final relay = RelayNostr(
      store,
      identity: identity,
      consoleStatsInterval: const Duration(milliseconds: 300),
    );
    await relay.listen(port: 0);
    final clients = <WsClient>[];
    try {
      // Two fake clients from the same IP: distinct IPs = 1.
      for (var i = 0; i < 2; i++) {
        clients.add(
          WsClient(await WebSocket.connect('ws://127.0.0.1:${relay.port}')),
        );
      }
      final keys = NostrKeys.generate();
      final ok = await publish(
        clients.first,
        Event.create(keys, kind: 1, content: 'hola'),
      );
      expect(ok[2], isTrue);
      // A record with 1 event total, +1 since startup, 1 IP
      // (an earlier record may still show the empty relay).
      bool hasRecord(int total, int added) => relay.session.stats.records.any(
        (r) =>
            r.totalEvents == total &&
            r.addedEvents == added &&
            r.distinctIps == 1,
      );
      await _until(() => hasRecord(1, 1));
      // Session counters saw the IP and the event.
      expect(relay.session.stats.ips.keys, contains('127.0.0.1'));
      expect(relay.session.stats.kindCounts[1], 1);
      expect(relay.session.stats.pubkeyCounts[keys.publicKey], 1);
      // After another event: total 2, +1 again.
      final ok2 = await publish(
        clients.last,
        Event.create(keys, kind: 1, content: 'otro'),
      );
      expect(ok2[2], isTrue);
      await _until(() => hasRecord(2, 1));
      // NIP-11 stays clean: no statistics, no IPs.
      final http = HttpClient();
      final req = await http.getUrl(
        Uri.parse('http://127.0.0.1:${relay.port}/'),
      );
      final body = await (await req.close())
          .transform(const SystemEncoding().decoder)
          .join();
      http.close();
      expect(body, isNot(contains('estadísticas')));
      expect(body, isNot(contains('127.0.0.1')));
    } finally {
      for (final c in clients) {
        await c.ws.close();
      }
      await relay.stop();
      store.close();
      await dir.delete(recursive: true);
    }
  });
}

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('condition not met in 15 s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
