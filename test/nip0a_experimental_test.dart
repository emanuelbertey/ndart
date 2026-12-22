/// Experimental NIP-0A (PAKRR): TOML config, NIP-11 declaration
/// only with the flag, kind 20007 and PUT/GET gateway.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ndart/event.dart';
import 'package:ndart/experimental.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/nip19.dart';
import 'package:ndart/pakrr.dart';
import 'package:ndart/relay_config.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

Event _envelope(NostrKeys keys, List<String> relays, {int? ts}) {
  final dns = buildPakrrDnsPacket(relays);
  return Event.create(
    keys,
    kind: pakrrKind,
    content: base64Encode(dns),
    createdAt: ts,
  );
}

Uint8List _payload(NostrKeys keys, List<String> relays, int tsUs) {
  final dns = buildPakrrDnsPacket(relays);
  final id = Event.computeId(
    keys.publicKey,
    tsUs ~/ 1000000,
    pakrrKind,
    [],
    base64Encode(dns),
  );
  final sig = keys.sign(hexToBytes(id));
  final payload = Uint8List(72 + dns.length)
    ..setRange(0, 64, hexToBytes(sig))
    ..setRange(72, 72 + dns.length, dns);
  for (var i = 0; i < 8; i++) {
    payload[64 + i] = (tsUs >> (56 - 8 * i)) & 0xFF;
  }
  return payload;
}

void main() {
  group('experimental config', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('exp'));
    tearDown(() => dir.delete(recursive: true));

    Future<(RelayConfig, List<String>)> load(String toml) async {
      final f = File('${dir.path}/relay.toml');
      await f.writeAsString(toml);
      return RelayConfig.load(path: f.path, environment: {});
    }

    test('without key: nothing experimental, no warnings', () async {
      final (c, notices) = await load('[server]\nname = "x"\n');
      expect(c.experimentalNips, isEmpty);
      expect(c.experimentalEnabled('nip-0a'), isFalse);
      expect(notices, isEmpty);
    });

    test('normalizes variants and Spanish alias', () async {
      final (c, notices) = await load(
        '[server]\nexperimental = ["NIP-0A", "0a", "nip-0a"]\n',
      );
      expect(c.experimentalNips, {'0A'});
      expect(notices, isEmpty);
      final (c2, _) = await load('[servidor]\nexperimentales = ["nip-0a"]\n');
      expect(c2.experimentalEnabled('0A'), isTrue);
      final (c3, _) = await load('experimental = ["nip-0a"]\n');
      expect(c3.experimentalEnabled('nip-0a'), isTrue);
    });

    test('unknown ones warn and do not break', () async {
      final (c, notices) = await load(
        '[server]\nexperimental = ["nip-0a", "nip-falso", "??"]\n',
      );
      expect(c.experimentalNips, {'0A'});
      expect(notices.length, 2);
      expect(notices.join(), contains('nip-falso'));
    });

    test('invalid type warns and ignores', () async {
      final (c, notices) = await load('[server]\nexperimental = "nip-0a"\n');
      expect(c.experimentalNips, isEmpty);
      expect(notices, isNotEmpty);
    });

    test('normalizeExperimentalName', () {
      expect(normalizeExperimentalName(' nip-0a '), '0A');
      expect(normalizeExperimentalName('0A'), '0A');
      expect(normalizeExperimentalName(''), isNull);
      expect(normalizeExperimentalName('nip-'), isNull);
    });
  });

  group('_write DNS packet', () {
    test('round trip', () {
      final dns = buildPakrrDnsPacket([
        'wss://relay.example.com/',
        'wss://otro.example.com/nostr',
      ]);
      expect(pakrrWriteRelays(dns), [
        'wss://relay.example.com/',
        'wss://otro.example.com/nostr',
      ]);
    });

    test('without _write or bad URL: invalid', () {
      expect(
        pakrrWriteRelays(buildPakrrDnsPacket(['https://x.example.com'])),
        isNull,
      );
      expect(pakrrWriteRelays([1, 2, 3]), isNull);
    });
  });

  group('relay with and without flag', () {
    test('without flag: does not declare 0A and rejects 20007', () async {
      final r = await start(config: const RelayConfig());
      addTearDown(r.close);
      final info = await r.info11();
      expect(info['supported_nip_extensions'], isNot(contains('0A')));
      expect(info.containsKey('experimental_nips'), isFalse);
      expect((info['supported_nips'] as List).length, 86);
      final c = await r.connect();
      final ok = await publish(
        c,
        _envelope(NostrKeys.generate(), ['wss://relay.example.com/']),
      );
      expect(ok[2], isFalse);
      expect(ok[3], contains('experimental'));
      await c.ws.close();
    });

    test('with flag: declares, accepts 20007 and serves gateway', () async {
      final r = await start(
        config: const RelayConfig(experimentalNips: {'0A'}),
      );
      addTearDown(r.close);
      final info = await r.info11();
      expect(info['supported_nip_extensions'], contains('0A'));
      expect(info['experimental_nips'], ['nip-0a']);

      final keys = NostrKeys.generate();
      final c = await r.connect();
      final ok = await publish(
        c,
        _envelope(keys, ['wss://relay.example.com/']),
      );
      expect(ok[2], isTrue, reason: '$ok');
      await c.ws.close();

      // Gateway GET returns the stored packet.
      final npub = encodeNpub(keys.publicKey);
      final client = HttpClient();
      var req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${r.port}/$npub'),
      );
      var resp = await req.close();
      expect(resp.statusCode, 200);
      final body = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(pakrrWriteRelays(body.sublist(72)), ['wss://relay.example.com/']);

      // Newer PUT replaces; old PUT gives 409; bad
      // signature gives 400.
      final nowUs = DateTime.now().microsecondsSinceEpoch;
      final fresh = _payload(keys, [
        'wss://nuevo.example.com/',
      ], nowUs + 1000000);
      req = await client.putUrl(Uri.parse('http://127.0.0.1:${r.port}/$npub'));
      req.add(fresh);
      resp = await req.close();
      expect(resp.statusCode, 204);
      expect(resp.headers.value('pakrr-dht-stored-nodes'), '1');
      await resp.drain<void>();

      req = await client.putUrl(Uri.parse('http://127.0.0.1:${r.port}/$npub'));
      req.add(fresh);
      resp = await req.close();
      expect(resp.statusCode, 409);
      await resp.drain<void>();

      final bad = Uint8List.fromList(fresh)..[0] ^= 0xFF;
      req = await client.putUrl(Uri.parse('http://127.0.0.1:${r.port}/$npub'));
      req.add(bad);
      resp = await req.close();
      expect(resp.statusCode, 400);
      await resp.drain<void>();

      // Unknown npub: 404.
      final other = encodeNpub(NostrKeys.generate().publicKey);
      req = await client.getUrl(Uri.parse('http://127.0.0.1:${r.port}/$other'));
      resp = await req.close();
      expect(resp.statusCode, 404);
      await resp.drain<void>();
      client.close();
    });

    test('with flag: invalid 20007 is rejected', () async {
      final r = await start(
        config: const RelayConfig(experimentalNips: {'0A'}),
      );
      addTearDown(r.close);
      final c = await r.connect();
      final keys = NostrKeys.generate();
      final garbage = Event.create(
        keys,
        kind: pakrrKind,
        content: base64Encode([1, 2, 3]),
      );
      var ok = await publish(c, garbage);
      expect(ok[2], isFalse);
      final withTags = Event.create(
        keys,
        kind: pakrrKind,
        content: base64Encode(
          buildPakrrDnsPacket(['wss://relay.example.com/']),
        ),
        tags: [
          ['t', 'x'],
        ],
      );
      ok = await publish(c, withTags);
      expect(ok[2], isFalse);
      await c.ws.close();
    });
  });
}
