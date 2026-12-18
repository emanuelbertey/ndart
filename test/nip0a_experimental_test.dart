/// NIP-0A experimental (PAKRR): config TOML, declaración
/// NIP-11 solo con el flag, kind 20007 y gateway PUT/GET.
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

import 'ayuda_relay.dart';

Event _sobre(NostrKeys claves, List<String> relays, {int? ts}) {
  final dns = buildPakrrDnsPacket(relays);
  return Event.create(claves,
      kind: pakrrKind, content: base64Encode(dns), createdAt: ts);
}

Uint8List _payload(NostrKeys claves, List<String> relays, int tsUs) {
  final dns = buildPakrrDnsPacket(relays);
  final id = Event.computeId(
      claves.publicKey, tsUs ~/ 1000000, pakrrKind, [], base64Encode(dns));
  final sig = claves.sign(hexToBytes(id));
  final payload = Uint8List(72 + dns.length)
    ..setRange(0, 64, hexToBytes(sig))
    ..setRange(72, 72 + dns.length, dns);
  for (var i = 0; i < 8; i++) {
    payload[64 + i] = (tsUs >> (56 - 8 * i)) & 0xFF;
  }
  return payload;
}

void main() {
  group('config experimental', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('exp'));
    tearDown(() => dir.delete(recursive: true));

    Future<(RelayConfig, List<String>)> cargar(String toml) async {
      final f = File('${dir.path}/relay.toml');
      await f.writeAsString(toml);
      return RelayConfig.load(path: f.path, environment: {});
    }

    test('sin clave: nada experimental, sin avisos', () async {
      final (c, avisos) = await cargar('[server]\nname = "x"\n');
      expect(c.experimentalNips, isEmpty);
      expect(c.experimentalEnabled('nip-0a'), isFalse);
      expect(avisos, isEmpty);
    });

    test('normaliza variantes y alias español', () async {
      final (c, avisos) =
          await cargar('[server]\nexperimental = ["NIP-0A", "0a", "nip-0a"]\n');
      expect(c.experimentalNips, {'0A'});
      expect(avisos, isEmpty);
      final (c2, _) = await cargar('[servidor]\nexperimentales = ["nip-0a"]\n');
      expect(c2.experimentalEnabled('0A'), isTrue);
      final (c3, _) = await cargar('experimental = ["nip-0a"]\n');
      expect(c3.experimentalEnabled('nip-0a'), isTrue);
    });

    test('desconocidos avisan y no rompen', () async {
      final (c, avisos) = await cargar(
          '[server]\nexperimental = ["nip-0a", "nip-falso", "??"]\n');
      expect(c.experimentalNips, {'0A'});
      expect(avisos.length, 2);
      expect(avisos.join(), contains('nip-falso'));
    });

    test('tipo inválido avisa e ignora', () async {
      final (c, avisos) = await cargar('[server]\nexperimental = "nip-0a"\n');
      expect(c.experimentalNips, isEmpty);
      expect(avisos, isNotEmpty);
    });

    test('normalizeExperimentalName', () {
      expect(normalizeExperimentalName(' nip-0a '), '0A');
      expect(normalizeExperimentalName('0A'), '0A');
      expect(normalizeExperimentalName(''), isNull);
      expect(normalizeExperimentalName('nip-'), isNull);
    });
  });

  group('paquete DNS _write', () {
    test('ida y vuelta', () {
      final dns = buildPakrrDnsPacket(
          ['wss://relay.example.com/', 'wss://otro.example.com/nostr']);
      expect(pakrrWriteRelays(dns),
          ['wss://relay.example.com/', 'wss://otro.example.com/nostr']);
    });

    test('sin _write o URL mala: inválido', () {
      expect(pakrrWriteRelays(buildPakrrDnsPacket(['https://x.example.com'])),
          isNull);
      expect(pakrrWriteRelays([1, 2, 3]), isNull);
    });
  });

  group('relay con y sin flag', () {
    test('sin flag: no declara 0A y rechaza 20007', () async {
      final r = await levantar(config: const RelayConfig());
      addTearDown(r.close);
      final info = await r.info11();
      expect(info['supported_nip_extensions'], isNot(contains('0A')));
      expect(info.containsKey('experimental_nips'), isFalse);
      expect((info['supported_nips'] as List).length, 86);
      final c = await r.conectar();
      final ok = await publicar(
          c, _sobre(NostrKeys.generate(), ['wss://relay.example.com/']));
      expect(ok[2], isFalse);
      expect(ok[3], contains('experimental'));
      await c.ws.close();
    });

    test('con flag: declara, acepta 20007 y sirve gateway', () async {
      final r =
          await levantar(config: const RelayConfig(experimentalNips: {'0A'}));
      addTearDown(r.close);
      final info = await r.info11();
      expect(info['supported_nip_extensions'], contains('0A'));
      expect(info['experimental_nips'], ['nip-0a']);

      final claves = NostrKeys.generate();
      final c = await r.conectar();
      final ok =
          await publicar(c, _sobre(claves, ['wss://relay.example.com/']));
      expect(ok[2], isTrue, reason: '$ok');
      await c.ws.close();

      // GET del gateway devuelve el paquete guardado.
      final npub = encodeNpub(claves.publicKey);
      final cliente = HttpClient();
      var req =
          await cliente.getUrl(Uri.parse('http://127.0.0.1:${r.port}/$npub'));
      var resp = await req.close();
      expect(resp.statusCode, 200);
      final body = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(pakrrWriteRelays(body.sublist(72)), ['wss://relay.example.com/']);

      // PUT más nuevo reemplaza; PUT viejo da 409; firma
      // mala da 400.
      final ahoraUs = DateTime.now().microsecondsSinceEpoch;
      final nuevo =
          _payload(claves, ['wss://nuevo.example.com/'], ahoraUs + 1000000);
      req = await cliente.putUrl(Uri.parse('http://127.0.0.1:${r.port}/$npub'));
      req.add(nuevo);
      resp = await req.close();
      expect(resp.statusCode, 204);
      expect(resp.headers.value('pakrr-dht-stored-nodes'), '1');
      await resp.drain<void>();

      req = await cliente.putUrl(Uri.parse('http://127.0.0.1:${r.port}/$npub'));
      req.add(nuevo);
      resp = await req.close();
      expect(resp.statusCode, 409);
      await resp.drain<void>();

      final malo = Uint8List.fromList(nuevo)..[0] ^= 0xFF;
      req = await cliente.putUrl(Uri.parse('http://127.0.0.1:${r.port}/$npub'));
      req.add(malo);
      resp = await req.close();
      expect(resp.statusCode, 400);
      await resp.drain<void>();

      // npub desconocido: 404.
      final otro = encodeNpub(NostrKeys.generate().publicKey);
      req = await cliente.getUrl(Uri.parse('http://127.0.0.1:${r.port}/$otro'));
      resp = await req.close();
      expect(resp.statusCode, 404);
      await resp.drain<void>();
      cliente.close();
    });

    test('con flag: 20007 inválido se rechaza', () async {
      final r =
          await levantar(config: const RelayConfig(experimentalNips: {'0A'}));
      addTearDown(r.close);
      final c = await r.conectar();
      final claves = NostrKeys.generate();
      final basura = Event.create(claves,
          kind: pakrrKind, content: base64Encode([1, 2, 3]));
      var ok = await publicar(c, basura);
      expect(ok[2], isFalse);
      final conTags = Event.create(claves,
          kind: pakrrKind,
          content:
              base64Encode(buildPakrrDnsPacket(['wss://relay.example.com/'])),
          tags: [
            ['t', 'x']
          ]);
      ok = await publicar(c, conTags);
      expect(ok[2], isFalse);
      await c.ws.close();
    });
  });
}
