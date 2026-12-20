/// WebSocket multi-isolate (ws_workers.dart): reparto,
/// límites por IP exactos entre isolates, broadcast que
/// cruza isolates, duplicado entre isolates, privado solo
/// a su dueño, ban/blockip propagados, firma verificada
/// en el worker, pool lector apagado por defecto con WS
/// multi y fallback a un isolate. Config: WS 8, SQL 0, cuckoo 8.
library;

import 'dart:io';

import 'package:ndart/event.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/ws_shard.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

Future<(RelayConfig, List<String>)> cargarToml(String texto) async {
  final dir = await Directory.systemTemp.createTemp('ws_cfg');
  final f = File('${dir.path}/relay.toml');
  await f.writeAsString(texto);
  final r = RelayConfig.load(path: f.path, environment: const {});
  await dir.delete(recursive: true);
  return r;
}

void main() {
  group('config isolates WS 8 / SQL 0 / cuckoo 8', () {
    test('defaults: ws 8, sql readers 0 (off), cuckoo 8 MB', () {
      const c = RelayConfig();
      expect(c.wsWorkers, 8);
      expect(c.sqlReaderWorkers, 0);
      expect(c.cuckooCacheMb, 8);
      expect(c.sqlReaderWorkersExplicit, isFalse);
    });

    test('TOML explicit values; sql explicit flag set', () async {
      final (c, avisos) = await cargarToml('[server]\n'
          'ws_workers = 4\n'
          'sql_reader_workers = 2\n'
          '[cache]\n'
          'cuckoo_mb = 16\n');
      expect(c.wsWorkers, 4);
      expect(c.sqlReaderWorkers, 2);
      expect(c.sqlReaderWorkersExplicit, isTrue);
      expect(c.cuckooCacheMb, 16);
      expect(avisos.where((a) => a.contains('ws_workers')), isEmpty);
    });

    test('invalid value warns and keeps default 8', () async {
      final (c, avisos) = await cargarToml('[server]\nws_workers = "x"\n');
      expect(c.wsWorkers, 8);
      expect(avisos.any((a) => a.contains('ws_workers')), isTrue);
    });

    test('no Spanish aliases for the new keys', () async {
      final (c, avisos) = await cargarToml('[server]\n'
          'trabajadores_ws = 2\n'
          'lectores_sql = 2\n');
      expect(c.wsWorkers, 8);
      expect(c.sqlReaderWorkers, 0);
      expect(c.sqlReaderWorkersExplicit, isFalse);
      expect(avisos.length, greaterThanOrEqualTo(2));
    });

    test('ipShard is stable and spreads', () {
      expect(ipShard('203.0.113.7', 4), ipShard('203.0.113.7', 4));
      final vistos = {for (var i = 0; i < 200; i++) ipShard('203.0.113.$i', 4)};
      expect(vistos.length, 4);
    });
  });

  group('multi-isolate relay', () {
    late RelayTest r;
    setUp(() async {
      r = await levantar(config: const RelayConfig(wsWorkers: 4));
    });
    tearDown(() => r.close());

    test('listeners > 1, reader pool off, verify pool capped', () {
      expect(r.relay.wsListeners, greaterThan(1));
      // WS isolates read SQL themselves: no reader pool.
      expect(r.relay.sqlReaderWorkers, 0);
      // Workers verify their own EVENTs: main pool is 1.
      expect(r.relay.verificationWorkers, 1);
    });

    test('connections spread and broadcast crosses isolates', () async {
      final clientes = <ClienteWs>[];
      for (var i = 0; i < 24; i++) {
        clientes.add(await r.conectar());
      }
      final counts = await r.relay.wsConnectionCounts();
      expect(counts.where((c) => c > 0).length, greaterThanOrEqualTo(2),
          reason: 'counts=$counts');
      for (final c in clientes) {
        c.enviar([
          'REQ',
          's',
          {
            'kinds': [1]
          }
        ]);
      }
      for (final c in clientes) {
        var m = await c.siguiente();
        while (m[0] != 'EOSE') {
          m = await c.siguiente();
        }
      }
      final claves = NostrKeys.generate();
      final evento = Event.create(claves, kind: 1, content: 'hola multi');
      final editor = await r.conectar();
      final ok = await publicar(editor, evento);
      expect(ok[2], isTrue, reason: '$ok');
      await editor.ws.close();
      for (final c in clientes) {
        final m = await c.siguiente();
        expect(m[0], 'EVENT');
        expect((m[2] as Map)['id'], evento.id);
      }
      for (final c in clientes) {
        await c.ws.close();
      }
    });

    test('duplicate across connections stored once; bad sig rejected',
        () async {
      final a = await r.conectar();
      final b = await r.conectar();
      final claves = NostrKeys.generate();
      final evento = Event.create(claves, kind: 1, content: 'dup');
      expect((await publicar(a, evento))[2], isTrue);
      final ok2 = await publicar(b, evento);
      expect(ok2[2], isTrue);
      expect('${ok2[3]}', contains('duplicate'));
      final pedido = await pedir(b, 'q', {
        'ids': [evento.id]
      });
      expect(pedido.eventos.length, 1);
      // Firma inválida: el worker la rechaza sin guardar.
      final malo = evento.toJson();
      malo['content'] = 'otro';
      b.enviar(['EVENT', malo]);
      final okMalo = await b.siguiente();
      expect(okMalo[0], 'OK');
      expect(okMalo[2], isFalse);
      await a.ws.close();
      await b.ws.close();
    });

    test('private 30078 only to its authenticated owner', () async {
      final dueno = await r.conectar();
      final otro = await r.conectar();
      final claves = NostrKeys.generate();
      await autenticar(dueno, claves);
      final evento =
          Event.create(claves, kind: 30078, content: 'secreto', tags: [
        ['d', 'app']
      ]);
      expect((await publicar(dueno, evento))[2], isTrue);
      final ajeno = await pedir(otro, 'q1', {
        'kinds': [30078]
      });
      expect(ajeno.eventos, isEmpty);
      final propio = await pedir(dueno, 'q2', {
        'kinds': [30078]
      });
      expect(propio.eventos.length, 1);
      await dueno.ws.close();
      await otro.ws.close();
    });

    test('banpubkey rejects then unban accepts; NIP-11 works', () async {
      final c = await r.conectar();
      final claves = NostrKeys.generate();
      final e1 = Event.create(claves, kind: 1, content: 'antes');
      expect((await publicar(c, e1))[2], isTrue);
      r.relay.session.management.addToList('banpubkey', claves.publicKey);
      final e2 = Event.create(claves, kind: 1, content: 'baneado');
      expect((await publicar(c, e2))[2], isFalse);
      r.relay.session.management.removeFromList('banpubkey', claves.publicKey);
      final e3 = Event.create(claves, kind: 1, content: 'desbaneado');
      expect((await publicar(c, e3))[2], isTrue);
      final info = await r.info11();
      expect(info['name'], isNotNull);
      await c.ws.close();
    });

    test('blockip propagates to workers and lifts', () async {
      r.relay.session.management.addToList('blockip', '127.0.0.1');
      var rechazado = false;
      for (var i = 0; i < 20 && !rechazado; i++) {
        try {
          final c = await r.conectar();
          await c.ws.close();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        } catch (_) {
          rechazado = true;
        }
      }
      expect(rechazado, isTrue);
      r.relay.session.management.removeFromList('blockip', '127.0.0.1');
      ClienteWs? c;
      for (var i = 0; i < 20 && c == null; i++) {
        try {
          c = await r.conectar();
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      expect(c, isNotNull);
      await c!.ws.close();
    });
  });

  test('per-IP cap exact across isolates', () async {
    final r = await levantar(
        config: const RelayConfig(wsWorkers: 4, maxConnectionsPerIp: 2));
    addTearDown(r.close);
    final abiertas = <ClienteWs>[];
    var rechazadas = 0;
    for (var i = 0; i < 6; i++) {
      try {
        abiertas.add(await r.conectar());
      } catch (_) {
        rechazadas++;
      }
    }
    expect(abiertas.length, 2);
    expect(rechazadas, 4);
    for (final c in abiertas) {
      await c.ws.close();
    }
  });

  test('explicit sql_reader_workers reactivates reader pool', () async {
    final r = await levantar(
        config: const RelayConfig(
            wsWorkers: 4, sqlReaderWorkers: 2, sqlReaderWorkersExplicit: true));
    addTearDown(r.close);
    expect(r.relay.wsListeners, greaterThan(1));
    expect(r.relay.sqlReaderWorkers, greaterThan(0));
  });

  test('single isolate: reader pool off by default, explicit on', () async {
    final r = await levantar(config: const RelayConfig(wsWorkers: 1));
    addTearDown(r.close);
    expect(r.relay.wsListeners, 1);
    expect(r.relay.sqlReaderWorkers, 0);
    final r2 = await levantar(
        config: const RelayConfig(
            wsWorkers: 1, sqlReaderWorkers: 2, sqlReaderWorkersExplicit: true));
    addTearDown(r2.close);
    expect(r2.relay.sqlReaderWorkers, greaterThan(0));
  });

  test('ws_workers = 0 in TOML: main isolate only, classic behavior', () async {
    final (c, _) = await cargarToml('[server]\nws_workers = 0\n');
    expect(c.wsWorkers, 0);
    final r = await levantar(config: c);
    addTearDown(r.close);
    expect(r.relay.wsListeners, 1);
    final a = await r.conectar();
    final b = await r.conectar();
    b.enviar([
      'REQ',
      's',
      {
        'kinds': [1]
      }
    ]);
    expect((await b.siguiente())[0], 'EOSE');
    final claves = NostrKeys.generate();
    final evento = Event.create(claves, kind: 1, content: 'solo principal');
    expect((await publicar(a, evento))[2], isTrue);
    final vivo = await b.siguiente();
    expect(vivo[0], 'EVENT');
    expect((vivo[2] as Map)['id'], evento.id);
    final pedido = await pedir(b, 'q', {
      'kinds': [1]
    });
    expect(pedido.eventos.length, 1);
    await a.ws.close();
    await b.ws.close();
  });

  test('in-memory fallback: one isolate, publish and REQ work', () async {
    final store = SqliteStore.open(':memory:', const RelayConfig());
    final relay = RelayNostr(store, config: const RelayConfig(wsWorkers: 8));
    await relay.listen(port: 0);
    addTearDown(() async {
      await relay.stop();
      store.close();
    });
    expect(relay.wsListeners, 1);
    final c =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
    final claves = NostrKeys.generate();
    final evento = Event.create(claves, kind: 1, content: 'memoria');
    expect((await publicar(c, evento))[2], isTrue);
    final pedido = await pedir(c, 'q', {
      'kinds': [1]
    });
    expect(pedido.eventos.length, 1);
    await c.ws.close();
  });
}
