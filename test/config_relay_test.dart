// relay.toml configuration: parser, precedence env > toml >
// default, MB per cache with LRU eviction by bytes and
// independent, NIP-11 identity from TOML and reconnect
// cooldown per IP only after abuse.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/cache_lru.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

Future<File> _toml(Directory dir, String content) async {
  final f = File('${dir.path}/relay.toml');
  await f.writeAsString(content);
  return f;
}

void main() {
  group('parser TOML', () {
    test('sections, types and comments', () {
      final table = parseToml('''
# comentario
[server]
name = "mi relay"  # comentario tras valor
admins = ["abc", "def"]
[limits]
max_message = 131_072
reconnect_wait_seconds = 5
''');
      expect(table['server']!['name'], 'mi relay');
      expect(table['server']!['admins'], ['abc', 'def']);
      expect(table['limits']!['max_message'], 131072);
    });

    test('invalid throws FormatException with line', () {
      expect(() => parseToml('[cache]\ngroups_mb =\n'), throwsFormatException);
      expect(() => parseToml('esto no es toml'), throwsFormatException);
    });
  });

  group('relay.toml loading', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('config'));
    tearDown(() => dir.delete(recursive: true));

    test('no file: defaults, no warnings', () {
      final (c, notices) = RelayConfig.load(
        path: '${dir.path}/no.toml',
        environment: {},
      );
      // Nonexistent explicit path warns; values are default.
      expect(c.name, 'ndart');
      expect(c.maxConnectionsPerIp, 100);
      // Global upgrade bucket defaults: the stock values.
      expect(c.totalUpgradeBurst, 1000);
      expect(c.totalUpgradesPerSecond, 100);
      expect(notices, isNotEmpty);
    });

    test('valid file applies server, cache and limits', () async {
      final f = await _toml(dir, '''
[server]
name = "xlbit"
icon_url = "https://example.com/icon.png"
description = "mi relay"
[cache]
groups_mb = 8
verification_mb = 4
[limits]
max_connections_per_ip = 10
max_message = 65536
total_upgrade_burst = 5000
total_upgrades_per_second = 500
''');
      final (c, notices) = RelayConfig.load(path: f.path, environment: {});
      expect(notices, isEmpty);
      expect(c.name, 'xlbit');
      expect(c.iconUrl, 'https://example.com/icon.png');
      expect(c.groupsCacheMb, 8);
      expect(c.verificationCacheMb, 4);
      expect(c.maxConnectionsPerIp, 10);
      expect(c.maxMessage, 65536);
      expect(c.totalUpgradeBurst, 5000);
      expect(c.totalUpgradesPerSecond, 500);
    });

    test('Spanish 0.0.1 keys remain as aliases; English wins', () async {
      final f = await _toml(
        dir,
        '[servidor]\nnombre = "viejo"\ndescripcion = "relay viejo"\nicono_url = "https://example.com/icon.png"\npow_minimo = 3\n[cache]\ngrupos_mb = 8\ncola_salida_mb = 4\n[limites]\nmax_mensaje = 65536\nmax_conexiones_por_ip = 10\nreconexion_espera_segundos = 5\n[publicacion]\nauto_push = true\nrelays = ["wss://relay.example.com"]\nintervalo_segundos = 60\n[server]\nname = "nuevo"\n',
      );
      final (c, notices) = RelayConfig.load(path: f.path, environment: {});
      expect(notices, isEmpty);
      expect(c.name, 'nuevo'); // English wins over the alias
      expect(c.description, 'relay viejo');
      expect(c.iconUrl, 'https://example.com/icon.png');
      expect(c.minPow, 3);
      expect(c.groupsCacheMb, 8);
      expect(c.outputQueueMb, 4);
      expect(c.maxMessage, 65536);
      expect(c.maxConnectionsPerIp, 10);
      expect(c.reconnectWaitSeconds, 5);
      expect(c.autoPush, isTrue);
      expect(c.publicationRelays, ['wss://relay.example.com']);
      expect(c.publicationIntervalSeconds, 60);
    });

    test('invalid file: clear warning and defaults, no crash', () async {
      final f = await _toml(dir, '[cache]\ngroups_mb = "mucho"\n');
      final (c, notices) = RelayConfig.load(path: f.path, environment: {});
      expect(c.groupsCacheMb, const RelayConfig().groupsCacheMb);
      expect(notices.join(), contains('groups_mb'));
    });

    test('invalid total upgrade bucket: warning and defaults', () async {
      final f = await _toml(
        dir,
        '[limits]\ntotal_upgrade_burst = 0\ntotal_upgrades_per_second = "fast"\n',
      );
      final (c, notices) = RelayConfig.load(path: f.path, environment: {});
      expect(c.totalUpgradeBurst, 1000);
      expect(c.totalUpgradesPerSecond, 100);
      expect(notices.join(), contains('total_upgrade_burst'));
      expect(notices.join(), contains('total_upgrades_per_second'));
    });

    test('invalid icono_url is ignored with warning', () async {
      final f = await _toml(dir, '[server]\nicon_url = "no-es-url"\n');
      final (c, notices) = RelayConfig.load(path: f.path, environment: {});
      expect(c.iconUrl, isNull);
      expect(notices.join(), contains('icon_url'));
    });

    test('empty icon/banner/url: not configured, no warning', () async {
      final f = await _toml(
        dir,
        '[server]\nicon_url = ""\nbanner_url = ""\nurl = ""\n',
      );
      final (c, notices) = RelayConfig.load(path: f.path, environment: {});
      expect(c.iconUrl, isNull);
      expect(c.bannerUrl, isNull);
      expect(c.publicUrl, isNull);
      expect(notices, isEmpty);
    });

    test('environment overrides TOML; RELAY_RAM_MB splits', () async {
      final f = await _toml(dir, '[server]\nmin_pow = 8\n');
      final (c, _) = RelayConfig.load(
        path: f.path,
        environment: {'RELAY_MIN_POW': '12'},
      );
      expect(c.minPow, 12);
      final (bucket, bucketNotices) = RelayConfig.load(
        path: f.path,
        environment: {
          'RELAY_TOTAL_UPGRADE_BURST': '3000',
          'RELAY_TOTAL_UPGRADES_PER_SECOND': '0',
        },
      );
      expect(bucket.totalUpgradeBurst, 3000);
      // Invalid env value: warning, TOML/default kept.
      expect(bucket.totalUpgradesPerSecond, 100);
      expect(bucketNotices.join(), contains('RELAY_TOTAL_UPGRADES_PER_SECOND'));
      final (small, _) = RelayConfig.load(
        path: f.path,
        environment: {'RELAY_RAM_MB': '128'},
      );
      expect(small.totalCacheMb, lessThan(160));
      expect(small.groupsCacheMb, lessThan(c.groupsCacheMb));
    });
  });

  group('LRU cache by bytes', () {
    test('evicts the oldest until it fits its MB', () {
      final cache = CacheLruBytes<String, String>(
        byteBudget: 100,
        estimateBytes: (k, v) => k.length + v.length,
      );
      cache.save('a', 'x' * 40);
      cache.save('b', 'x' * 40);
      expect(cache['a'], isNotNull); // a stays recent
      cache.save('c', 'x' * 40); // evicts b, the oldest
      expect(cache.containsKey('b'), isFalse);
      expect(cache.containsKey('a'), isTrue);
      expect(cache.bytes, lessThanOrEqualTo(100));
    });

    test('second chance: read entries rotate, just-saved survives', () {
      final cache = CacheLruBytes<String, String>(
        byteBudget: 100,
        estimateBytes: (k, v) => k.length + v.length,
      );
      cache.save('a', 'x' * 40);
      cache.save('b', 'x' * 40);
      cache.save('c', 'x' * 40); // evicts a, never read
      expect(cache.containsKey('a'), isFalse);
      // Reads only mark the entries; order does not change
      // until an eviction scan rotates them.
      expect(cache['b'], isNotNull);
      expect(cache['c'], isNotNull);
      expect(cache.keys.toList(), ['b', 'c']);
      // Saving d overflows: b and c get their second
      // chance and rotate behind d, and d itself is never
      // evicted by its own save (callers use what they
      // just saved); b, its chance spent, is evicted.
      final evicted = cache.save('d', 'x' * 40);
      expect(evicted.map((e) => e.$1), ['b']);
      expect(cache.containsKey('c'), isTrue);
      expect(cache.containsKey('d'), isTrue);
      expect(cache.bytes, lessThanOrEqualTo(100));
    });

    test('entry larger than the budget is not stored', () {
      final cache = CacheLruBytes<String, String>(
        byteBudget: 10,
        estimateBytes: (k, v) => k.length + v.length,
      );
      cache.save('a', 'x' * 50);
      expect(cache.length, 0);
    });

    test('independent budgets: filling one does not evict another', () {
      CacheLruBytes<String, String> fresh() => CacheLruBytes(
        byteBudget: 100,
        estimateBytes: (k, v) => k.length + v.length,
      );
      final groups = fresh();
      final verification = fresh();
      verification.save('firma', 'x' * 40);
      for (var i = 0; i < 50; i++) {
        groups.save('g$i', 'x' * 40);
      }
      expect(verification.containsKey('firma'), isTrue);
      expect(groups.bytes, lessThanOrEqualTo(100));
    });
  });

  group('reconnect cooldown per IP', () {
    Future<({RelayNostr relay, SqliteStore store, Directory dir})> start(
      RelayConfig config,
    ) async {
      final dir = await Directory.systemTemp.createTemp('config_ws');
      final store = SqliteStore.open('${dir.path}/relay.db', config);
      final relay = RelayNostr(store, config: config);
      await relay.listen(port: 0);
      return (relay: relay, store: store, dir: dir);
    }

    test('abuse cools down, normal close does not, wait=0 disables', () async {
      // Abuse: cap 1 per IP, the second connection is rejected and
      // marks the IP; on closing the first, reconnecting waits.
      final config = RelayConfig(
        maxConnectionsPerIp: 1,
        reconnectWaitSeconds: 5,
      );
      final r = await start(config);
      addTearDown(() async {
        await r.relay.stop();
        r.store.close();
        await r.dir.delete(recursive: true);
      });
      final url = 'ws://127.0.0.1:${r.relay.port}';
      final ws1 = await WebSocket.connect(url);
      await expectLater(WebSocket.connect(url), throwsA(anything));
      await ws1.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await expectLater(
        WebSocket.connect(url),
        throwsA(anything),
        reason: 'the abusive IP is still cooling down',
      );

      // Honest: closes normally and reconnects instantly.
      final r2 = await start(
        RelayConfig(maxConnectionsPerIp: 10, reconnectWaitSeconds: 5),
      );
      addTearDown(() async {
        await r2.relay.stop();
        r2.store.close();
        await r2.dir.delete(recursive: true);
      });
      final url2 = 'ws://127.0.0.1:${r2.relay.port}';
      final ws2 = await WebSocket.connect(url2);
      await ws2.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final ws3 = await WebSocket.connect(url2);
      await ws3.close();

      // Wait 0: no cooldown even after abuse.
      final r3 = await start(
        RelayConfig(maxConnectionsPerIp: 1, reconnectWaitSeconds: 0),
      );
      addTearDown(() async {
        await r3.relay.stop();
        r3.store.close();
        await r3.dir.delete(recursive: true);
      });
      final url3 = 'ws://127.0.0.1:${r3.relay.port}';
      final ws4 = await WebSocket.connect(url3);
      await expectLater(WebSocket.connect(url3), throwsA(anything));
      await ws4.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final ws5 = await WebSocket.connect(url3);
      await ws5.close();
    });

    test('NIP-11 declares identity and icon from TOML', () async {
      final config = RelayConfig(
        name: 'xlbit',
        software: 'spacebit',
        version: '0.0.1',
        description: 'mi relay',
        iconUrl: 'https://example.com/icon.png',
        maxConnectionsPerIp: 10,
      );
      final r = await start(config);
      addTearDown(() async {
        await r.relay.stop();
        r.store.close();
        await r.dir.delete(recursive: true);
      });
      final client = HttpClient();
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${r.relay.port}/'),
      );
      final resp = await req.close();
      final info =
          jsonDecode(await resp.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      client.close();
      expect(info['name'], 'xlbit');
      expect(info['description'], 'mi relay');
      expect(info['icon'], 'https://example.com/icon.png');
      expect(info['software'], 'spacebit');
    });
  });
}
