/// Engine selection: [engine] name in relay.toml
/// (nostr+c by default, dart to force the Dart +
/// SQLite engine), the NDART_ENGINE environment
/// override, the encryption fallback reason, and the
/// nostr+c FFI availability contract — with no
/// libnostrc binary bundled for this platform,
/// NostrcEngine.start reports itself unavailable
/// instead of crashing, so the executable falls back
/// to the Dart engine; with the binary bundled, the
/// engine really opens, serves, counts and stops.
library;

import 'dart:io';

import 'package:ndart/nostrc_engine.dart';
import 'package:ndart/relay_config.dart';
import 'package:test/test.dart';

Future<File> _toml(Directory dir, String content) async {
  final f = File('${dir.path}/relay.toml');
  await f.writeAsString(content);
  return f;
}

void main() {
  group('[engine] configuration', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('engine'));
    tearDown(() => dir.delete(recursive: true));

    test('default is nostr+c, no warnings, no fallback reason', () {
      final (c, warnings) =
          RelayConfig.load(path: '${dir.path}/no.toml', environment: {});
      expect(c.engine, 'nostr+c');
      expect(c.engineIsNostrc, isTrue);
      expect(c.engineFallbackReason, isNull);
      // The missing explicit file warns; nothing else does.
      expect(warnings.where((w) => w.contains('[engine]')), isEmpty);
      expect(const RelayConfig().engine, 'nostr+c');
    });

    test('name = "dart" forces the Dart engine', () async {
      final f = await _toml(dir, '[engine]\nname = "dart"\n');
      final (c, warnings) = RelayConfig.load(path: f.path, environment: {});
      expect(warnings, isEmpty);
      expect(c.engine, 'dart');
      expect(c.engineIsNostrc, isFalse);
      expect(c.engineFallbackReason, contains('dart'));
    });

    test('name = "nostr+c" is accepted, case-insensitively', () async {
      final f = await _toml(dir, '[engine]\nname = "Nostr+C"\n');
      final (c, warnings) = RelayConfig.load(path: f.path, environment: {});
      expect(warnings, isEmpty);
      expect(c.engine, 'nostr+c');
    });

    test('invalid engine name warns and keeps the default', () async {
      final f = await _toml(dir, '[engine]\nname = "rust"\n');
      final (c, warnings) = RelayConfig.load(path: f.path, environment: {});
      expect(c.engine, 'nostr+c');
      expect(warnings.single, contains('[engine] name="rust" is invalid'));
    });

    test('non-string engine name warns and keeps the default', () async {
      final f = await _toml(dir, '[engine]\nname = 3\n');
      final (c, warnings) = RelayConfig.load(path: f.path, environment: {});
      expect(c.engine, 'nostr+c');
      expect(warnings.single, contains('[engine] name="3" is invalid'));
    });

    test('unknown [engine] key warns', () async {
      final f = await _toml(dir, '[engine]\nthreads = 4\n');
      final (c, warnings) = RelayConfig.load(path: f.path, environment: {});
      expect(c.engine, 'nostr+c');
      expect(warnings.single, contains('[engine] threads is unknown'));
    });

    test('NDART_ENGINE overrides the TOML', () async {
      final f = await _toml(dir, '[engine]\nname = "nostr+c"\n');
      final (c, warnings) = RelayConfig.load(
          path: f.path, environment: {'NDART_ENGINE': 'dart'});
      expect(warnings, isEmpty);
      expect(c.engine, 'dart');
    });

    test('NDART_ENGINE alone selects the engine', () {
      final (c, warnings) = RelayConfig.load(
          path: '${dir.path}/no.toml',
          environment: {'NDART_ENGINE': ' Dart '});
      expect(c.engine, 'dart');
      expect(warnings.where((w) => w.contains('NDART_ENGINE')), isEmpty);
    });

    test('invalid NDART_ENGINE warns and is ignored', () async {
      final f = await _toml(dir, '[engine]\nname = "dart"\n');
      final (c, warnings) = RelayConfig.load(
          path: f.path, environment: {'NDART_ENGINE': 'go'});
      expect(c.engine, 'dart');
      expect(warnings.single,
          contains('NDART_ENGINE="go" is invalid (nostr+c/dart)'));
    });

    test('database encryption forces the Dart fallback', () async {
      final f = await _toml(dir, '''
[engine]
name = "nostr+c"
[database]
encryption = "chacha20"
''');
      final (c, warnings) = RelayConfig.load(path: f.path, environment: {});
      expect(warnings, isEmpty);
      expect(c.engineIsNostrc, isTrue);
      expect(c.engineFallbackReason, contains('does not encrypt'));
    });

    test('copyWith carries the engine', () {
      expect(const RelayConfig().copyWith(engine: 'dart').engine, 'dart');
      expect(const RelayConfig(engine: 'dart').copyWith().engine, 'dart');
    });
  });

  group('nostr+c engine availability', () {
    test('start either serves or reports unavailable, never crashes',
        () async {
      final dir = await Directory.systemTemp.createTemp('nostrc');
      addTearDown(() => dir.delete(recursive: true));
      // A free port, released before the engine binds it.
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      try {
        final engine = await NostrcEngine.start(
          dataDir: '${dir.path}/data',
          port: port,
          name: 'ndart-test',
          privateEvents: false,
        );
        // libnostrc is bundled on this platform: it must
        // really answer, count and stop.
        addTearDown(engine.close);
        expect(engine.eventCount, greaterThanOrEqualTo(0));
        final threads = engine.threadsUsed;
        expect(threads.net, greaterThan(0));
        expect(threads.verify, greaterThan(0));
        expect(threads.write, greaterThan(0));
        expect(await engine.stop(), isTrue);
        expect(await engine.serveDone, isA<int>());
      } on NostrcEngineUnavailable catch (e) {
        // No binary for this platform (or the manifest
        // placeholders are still empty): the contract is
        // a clean, printable reason for the fallback.
        expect(e.reason, isNotEmpty);
      }
    });
  });
}
