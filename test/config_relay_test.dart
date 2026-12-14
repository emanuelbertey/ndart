/// Configuración relay.toml: parser, precedencia env > toml >
/// default, MB por cache con desalojo LRU por bytes e
/// independientes, identidad NIP-11 desde TOML y enfriamiento
/// de reconexión por IP solo tras abuso.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/cache_lru.dart';
import 'package:ndart/config_relay.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

Future<File> _toml(Directory dir, String contenido) async {
  final f = File('${dir.path}/relay.toml');
  await f.writeAsString(contenido);
  return f;
}

void main() {
  group('parser TOML', () {
    test('secciones, tipos y comentarios', () {
      final tabla = parsearToml('''
# comentario
[server]
name = "mi relay"  # comentario tras valor
admins = ["abc", "def"]
[limits]
max_message = 131_072
reconnect_wait_seconds = 5
''');
      expect(tabla['server']!['name'], 'mi relay');
      expect(tabla['server']!['admins'], ['abc', 'def']);
      expect(tabla['limits']!['max_message'], 131072);
    });

    test('inválido tira FormatException con línea', () {
      expect(() => parsearToml('[cache]\ngroups_mb =\n'),
          throwsFormatException);
      expect(() => parsearToml('esto no es toml'), throwsFormatException);
    });
  });

  group('carga relay.toml', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('config'));
    tearDown(() => dir.delete(recursive: true));

    test('sin archivo: defaults, sin avisos', () {
      final (c, avisos) =
          ConfigRelay.cargar(ruta: '${dir.path}/no.toml', entorno: {});
      // Ruta explícita inexistente avisa; los valores son default.
      expect(c.nombre, 'ndart');
      expect(c.maxConexionesPorIp, 100);
      expect(avisos, isNotEmpty);
    });

    test('archivo válido aplica servidor, cache y límites', () async {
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
''');
      final (c, avisos) = ConfigRelay.cargar(ruta: f.path, entorno: {});
      expect(avisos, isEmpty);
      expect(c.nombre, 'xlbit');
      expect(c.iconoUrl, 'https://example.com/icon.png');
      expect(c.cacheGruposMb, 8);
      expect(c.cacheVerificacionMb, 4);
      expect(c.maxConexionesPorIp, 10);
      expect(c.maxMensaje, 65536);
    });

    test('claves en español de 0.0.1 siguen como alias; inglés gana',
        () async {
      final f = await _toml(dir, '[servidor]\nnombre = "viejo"\ndescripcion = "relay viejo"\nicono_url = "https://example.com/icon.png"\npow_minimo = 3\n[cache]\ngrupos_mb = 8\ncola_salida_mb = 4\n[limites]\nmax_mensaje = 65536\nmax_conexiones_por_ip = 10\nreconexion_espera_segundos = 5\n[publicacion]\nauto_push = true\nrelays = ["wss://relay.example.com"]\nintervalo_segundos = 60\n[server]\nname = "nuevo"\n');
      final (c, avisos) = ConfigRelay.cargar(ruta: f.path, entorno: {});
      expect(avisos, isEmpty);
      expect(c.nombre, 'nuevo'); // English wins over the alias
      expect(c.descripcion, 'relay viejo');
      expect(c.iconoUrl, 'https://example.com/icon.png');
      expect(c.powMinimo, 3);
      expect(c.cacheGruposMb, 8);
      expect(c.colaSalidaMb, 4);
      expect(c.maxMensaje, 65536);
      expect(c.maxConexionesPorIp, 10);
      expect(c.reconexionEsperaSegundos, 5);
      expect(c.autoPush, isTrue);
      expect(c.relaysPublicacion, ['wss://relay.example.com']);
      expect(c.intervaloPublicacionSegundos, 60);
    });

    test('archivo inválido: aviso claro y defaults, no crash', () async {
      final f = await _toml(dir, '[cache]\ngroups_mb = "mucho"\n');
      final (c, avisos) = ConfigRelay.cargar(ruta: f.path, entorno: {});
      expect(c.cacheGruposMb, const ConfigRelay().cacheGruposMb);
      expect(avisos.join(), contains('groups_mb'));
    });

    test('icono_url inválida se ignora con aviso', () async {
      final f = await _toml(dir, '[server]\nicon_url = "no-es-url"\n');
      final (c, avisos) = ConfigRelay.cargar(ruta: f.path, entorno: {});
      expect(c.iconoUrl, isNull);
      expect(avisos.join(), contains('icon_url'));
    });

    test('icono/banner/url vacíos: no configurados, sin aviso',
        () async {
      final f = await _toml(dir,
          '[server]\nicon_url = ""\nbanner_url = ""\nurl = ""\n');
      final (c, avisos) = ConfigRelay.cargar(ruta: f.path, entorno: {});
      expect(c.iconoUrl, isNull);
      expect(c.bannerUrl, isNull);
      expect(c.urlPublica, isNull);
      expect(avisos, isEmpty);
    });

    test('entorno pisa al TOML; RELAY_RAM_MB reparte', () async {
      final f = await _toml(dir, '[server]\nmin_pow = 8\n');
      final (c, _) = ConfigRelay.cargar(
          ruta: f.path, entorno: {'RELAY_MIN_POW': '12'});
      expect(c.powMinimo, 12);
      final (chico, _) = ConfigRelay.cargar(
          ruta: f.path, entorno: {'RELAY_RAM_MB': '128'});
      expect(chico.totalCacheMb, lessThan(160));
      expect(chico.cacheGruposMb, lessThan(c.cacheGruposMb));
    });
  });

  group('cache LRU por bytes', () {
    test('desaloja el más viejo hasta entrar en su MB', () {
      final cache = CacheLruBytes<String, String>(
        presupuestoBytes: 100,
        estimarBytes: (k, v) => k.length + v.length,
      );
      cache.guardar('a', 'x' * 40);
      cache.guardar('b', 'x' * 40);
      expect(cache['a'], isNotNull); // a queda reciente
      cache.guardar('c', 'x' * 40); // desaloja b, el más viejo
      expect(cache.containsKey('b'), isFalse);
      expect(cache.containsKey('a'), isTrue);
      expect(cache.bytes, lessThanOrEqualTo(100));
    });

    test('entrada más grande que el presupuesto no se guarda', () {
      final cache = CacheLruBytes<String, String>(
        presupuestoBytes: 10,
        estimarBytes: (k, v) => k.length + v.length,
      );
      cache.guardar('a', 'x' * 50);
      expect(cache.length, 0);
    });

    test('presupuestos independientes: llenar uno no desaloja otro', () {
      CacheLruBytes<String, String> nuevo() => CacheLruBytes(
            presupuestoBytes: 100,
            estimarBytes: (k, v) => k.length + v.length,
          );
      final grupos = nuevo();
      final verificacion = nuevo();
      verificacion.guardar('firma', 'x' * 40);
      for (var i = 0; i < 50; i++) {
        grupos.guardar('g$i', 'x' * 40);
      }
      expect(verificacion.containsKey('firma'), isTrue);
      expect(grupos.bytes, lessThanOrEqualTo(100));
    });
  });

  group('enfriamiento de reconexión por IP', () {
    Future<({RelayNostr relay, AlmacenSqlite almacen, Directory dir})>
        levantar(ConfigRelay config) async {
      final dir = await Directory.systemTemp.createTemp('config_ws');
      final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db', config);
      final relay = RelayNostr(almacen, config: config);
      await relay.escuchar(puerto: 0);
      return (relay: relay, almacen: almacen, dir: dir);
    }

    test('abuso enfría, cierre normal no, espera=0 desactiva', () async {
      // Abuso: tope 1 por IP, la segunda conexión se rechaza y
      // marca la IP; al cerrar la primera, reconectar espera.
      final config = ConfigRelay(
          maxConexionesPorIp: 1, reconexionEsperaSegundos: 5);
      final r = await levantar(config);
      addTearDown(() async {
        await r.relay.detener();
        r.almacen.cerrar();
        await r.dir.delete(recursive: true);
      });
      final url = 'ws://127.0.0.1:${r.relay.puerto}';
      final ws1 = await WebSocket.connect(url);
      await expectLater(WebSocket.connect(url), throwsA(anything));
      await ws1.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await expectLater(WebSocket.connect(url), throwsA(anything),
          reason: 'la IP abusiva sigue enfriando');

      // Honesto: cierra normal y reconecta al instante.
      final r2 = await levantar(
          ConfigRelay(maxConexionesPorIp: 10, reconexionEsperaSegundos: 5));
      addTearDown(() async {
        await r2.relay.detener();
        r2.almacen.cerrar();
        await r2.dir.delete(recursive: true);
      });
      final url2 = 'ws://127.0.0.1:${r2.relay.puerto}';
      final ws2 = await WebSocket.connect(url2);
      await ws2.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final ws3 = await WebSocket.connect(url2);
      await ws3.close();

      // Espera 0: ni tras abuso hay enfriamiento.
      final r3 = await levantar(
          ConfigRelay(maxConexionesPorIp: 1, reconexionEsperaSegundos: 0));
      addTearDown(() async {
        await r3.relay.detener();
        r3.almacen.cerrar();
        await r3.dir.delete(recursive: true);
      });
      final url3 = 'ws://127.0.0.1:${r3.relay.puerto}';
      final ws4 = await WebSocket.connect(url3);
      await expectLater(WebSocket.connect(url3), throwsA(anything));
      await ws4.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final ws5 = await WebSocket.connect(url3);
      await ws5.close();
    });

    test('NIP-11 declara identidad e icono del TOML', () async {
      final config = ConfigRelay(
        nombre: 'xlbit',
        software: 'spacebit',
        version: '0.0.1',
        descripcion: 'mi relay',
        iconoUrl: 'https://example.com/icon.png',
        maxConexionesPorIp: 10,
      );
      final r = await levantar(config);
      addTearDown(() async {
        await r.relay.detener();
        r.almacen.cerrar();
        await r.dir.delete(recursive: true);
      });
      final cliente = HttpClient();
      final req =
          await cliente.getUrl(Uri.parse('http://127.0.0.1:${r.relay.puerto}/'));
      final resp = await req.close();
      final info = jsonDecode(await resp.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      cliente.close();
      expect(info['name'], 'xlbit');
      expect(info['description'], 'mi relay');
      expect(info['icon'], 'https://example.com/icon.png');
      expect(info['software'], 'spacebit');
    });
  });
}
