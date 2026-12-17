/// Ayuda compartida de los tests WS nuevos (62/67/43/77/86):
/// levanta relay en puerto efímero con SQLite temporal.
library;

import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/config_relay.dart';
import 'package:ndart/event.dart';
import 'package:ndart/identidad.dart';
import 'package:ndart/relay.dart';

import 'cliente_ws.dart';

class RelayTest {
  RelayTest(this.dir, this.almacen, this.relay, this.identidad);
  final Directory dir;
  final AlmacenSqlite almacen;
  final RelayNostr relay;
  final IdentidadRelay identidad;

  int get puerto => relay.puerto;
  String get url => 'ws://127.0.0.1:$puerto';

  Future<ClienteWs> conectar() async => ClienteWs(await WebSocket.connect(url));

  Future<Map<String, dynamic>> info11() async {
    final cliente = HttpClient();
    final req = await cliente.getUrl(Uri.parse('http://127.0.0.1:$puerto/'));
    final resp = await req.close();
    final texto = await resp.transform(utf8.decoder).join();
    cliente.close();
    return jsonDecode(texto) as Map<String, dynamic>;
  }

  Future<void> cerrar() async {
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  }
}

Future<RelayTest> levantar(
    {Set<String> admins = const {},
    String? urlPublica,
    int dificultadMinimaPow = 0,
    int topeClaimsPendientes = 1000,
    ConfigRelay? config}) async {
  final dir = await Directory.systemTemp.createTemp('relay_test');
  final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
  final identidad = IdentidadRelay.cargarOCrear('${dir.path}/id.key');
  final relay = RelayNostr(almacen,
      identidad: identidad,
      admins: admins,
      urlPublica: urlPublica,
      dificultadMinimaPow: dificultadMinimaPow,
      topeClaimsPendientes: topeClaimsPendientes,
      config: config);
  await relay.escuchar(puerto: 0);
  return RelayTest(dir, almacen, relay, identidad);
}

/// Publica y devuelve el OK (salta un AUTH previo si vino).
Future<List<dynamic>> publicar(ClienteWs c, Event e) async {
  c.enviar(['EVENT', e.toJson()]);
  var m = await c.siguiente();
  if (m[0] == 'AUTH') m = await c.siguiente();
  return m;
}

/// REQ hasta EOSE: devuelve eventos y el EOSE completo.
Future<({List<Map<String, dynamic>> eventos, List<dynamic> eose})> pedir(
    ClienteWs c, String id, Map<String, dynamic> filtro) async {
  c.enviar(['REQ', id, filtro]);
  final eventos = <Map<String, dynamic>>[];
  while (true) {
    final m = await c.siguiente();
    if (m[0] == 'AUTH') continue;
    if (m[0] == 'EOSE') {
      c.enviar(['CLOSE', id]);
      return (eventos: eventos, eose: m);
    }
    if (m[0] == 'CLOSED') {
      return (eventos: eventos, eose: m);
    }
    eventos.add((m[2] as Map).cast<String, dynamic>());
  }
}

/// Autentica NIP-42: pide 1059 para disparar el desafío.
Future<void> autenticar(ClienteWs c, ClavesNostr claves) async {
  c.enviar([
    'REQ',
    'auth-${claves.publica.substring(0, 8)}',
    {
      'kinds': [1059]
    }
  ]);
  final desafio = (await c.siguiente())[1] as String;
  await c.siguiente(); // CLOSED auth-required
  final auth = Event.create(claves, kind: 22242, content: '', tags: [
    ['relay', 'ws://127.0.0.1'],
    ['challenge', desafio],
  ]);
  c.enviar(['AUTH', auth.toJson()]);
  final ok = await c.siguiente();
  if (ok[2] != true) throw StateError('AUTH rechazado: $ok');
}
