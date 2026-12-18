/// Console statistics line: every interval it prints total
/// events, events added since the previous line and the
/// count of distinct connected IPs (never the addresses).
/// Console only; a failing counter skips the line.
library;

import 'dart:io';

import 'package:ndart/console_stats.dart';
import 'package:ndart/event.dart';
import 'package:ndart/identity.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

void main() {
  test('report counts total, added and distinct IPs', () {
    var total = 100;
    var ips = 3;
    final lines = <String>[];
    final stats = ConsoleStats(
      totalEvents: () => total,
      distinctConnectedIps: () => ips,
      log: lines.add,
    );
    stats.start();
    total = 263;
    expect(
        stats.report(),
        'estadísticas: eventos 263 (+163 nuevos), '
        'IP distintas conectadas: 3');
    // No clients and no new events: the line still prints.
    ips = 0;
    expect(
        stats.report(),
        'estadísticas: eventos 263 (+0 nuevos), '
        'IP distintas conectadas: 0');
    // Deletions shrink the total; added never goes negative.
    total = 260;
    expect(
        stats.report(),
        'estadísticas: eventos 260 (+0 nuevos), '
        'IP distintas conectadas: 0');
    stats.stop();
    expect(lines, hasLength(3));
  });

  test('a failing counter skips the line, nothing throws', () {
    final lines = <String>[];
    final stats = ConsoleStats(
      totalEvents: () => throw StateError('db gone'),
      distinctConnectedIps: () => 1,
      log: lines.add,
    );
    stats.start();
    expect(stats.report(), isNull);
    stats.stop();
    expect(lines, isEmpty);
  });

  test('relay prints the line on its interval, real clients', () async {
    final dir = await Directory.systemTemp.createTemp('stats_test');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final identity = RelayIdentity.loadOrCreate('${dir.path}/id.key');
    final lines = <String>[];
    final relay = RelayNostr(store,
        identity: identity,
        consoleStatsInterval: const Duration(milliseconds: 300),
        consoleLog: lines.add);
    await relay.listen(port: 0);
    final clients = <ClienteWs>[];
    try {
      // Two fake clients from the same IP: distinct IPs = 1.
      for (var i = 0; i < 2; i++) {
        clients.add(
            ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.port}')));
      }
      final keys = NostrKeys.generate();
      final ok = await publicar(
          clients.first, Event.create(keys, kind: 1, content: 'hola'));
      expect(ok[2], isTrue);
      // A line with 1 event total, +1 since startup, 1 IP
      // (an earlier line may still show the empty relay).
      const first = 'estadísticas: eventos 1 (+1 nuevos), '
          'IP distintas conectadas: 1';
      await _until(() => lines.contains(first));
      // After another event: total 2, +1 again.
      final ok2 = await publicar(
          clients.last, Event.create(keys, kind: 1, content: 'otro'));
      expect(ok2[2], isTrue);
      const second = 'estadísticas: eventos 2 (+1 nuevos), '
          'IP distintas conectadas: 1';
      await _until(() => lines.contains(second));
      // NIP-11 stays clean: no statistics, no IPs.
      final http = HttpClient();
      final req =
          await http.getUrl(Uri.parse('http://127.0.0.1:${relay.port}/'));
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
