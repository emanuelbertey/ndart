/// Test NIP-70 por WebSocket: evento protegido (tag ["-"]) sin
/// auth recibe desafío AUTH + OK auth-required y no se guarda;
/// autenticado como otro tampoco entra; el autor autenticado
/// (NIP-42) sí lo publica y queda en SQLite; un repost kind 6
/// que embebe el protegido se rechaza. NIP-11 declara 70.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

Event auth(ClavesNostr claves, String desafio) =>
    Event.create(claves, kind: 22242, content: '', tags: [
      ['relay', 'ws://127.0.0.1'],
      ['challenge', desafio],
    ]);

/// Publica esperando rechazo NIP-70: primero AUTH, después OK.
/// Devuelve el desafío emitido.
Future<String> publicarProtegidoRechazado(
    ClienteWs cliente, Event evento) async {
  cliente.enviar(['EVENT', evento.toJson()]);
  final desafioMsg = await cliente.siguiente();
  print('protegido sin autor autenticado -> $desafioMsg');
  expect(desafioMsg[0], 'AUTH');
  final ok = await cliente.siguiente();
  print('  -> $ok');
  expect(ok[0], 'OK');
  expect(ok[1], evento.id);
  expect(ok[2], isFalse);
  expect(ok[3], startsWith('auth-required:'));
  return desafioMsg[1] as String;
}

Future<void> autenticar(
    ClienteWs cliente, ClavesNostr claves, String desafio) async {
  cliente.enviar(['AUTH', auth(claves, desafio).toJson()]);
  final ok = await cliente.siguiente();
  print('AUTH -> $ok');
  expect(ok[0], 'OK');
  expect(ok[2], isTrue, reason: '$ok');
}

void main() {
  test('NIP-70: protegido solo lo publica su autor autenticado', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip70_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final url = 'ws://127.0.0.1:${relay.puerto}';
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final protegido =
        Event.create(ana, kind: 1, content: 'solo para este relay', tags: [
      ['-']
    ]);

    // Anónimo: AUTH + auth-required, y no queda guardado.
    final wsAnon = await WebSocket.connect(url);
    final anon = ClienteWs(wsAnon);
    await publicarProtegidoRechazado(anon, protegido);
    expect(almacen.cantidad, 0);

    // Bypass con ["-", "x"]: también protegido, también rechazado.
    final conExtra = Event.create(ana, kind: 1, content: 'bypass', tags: [
      ['-', 'x']
    ]);
    await publicarProtegidoRechazado(anon, conExtra);
    expect(almacen.cantidad, 0);

    // Beto autenticado como Beto: sigue sin poder publicar lo de Ana.
    final wsBeto = await WebSocket.connect(url);
    final clienteBeto = ClienteWs(wsBeto);
    final desafioBeto =
        await publicarProtegidoRechazado(clienteBeto, protegido);
    await autenticar(clienteBeto, beto, desafioBeto);
    await publicarProtegidoRechazado(clienteBeto, protegido);
    expect(almacen.cantidad, 0);

    // Ana: primer intento dispara AUTH, se autentica y republica.
    final wsAna = await WebSocket.connect(url);
    final clienteAna = ClienteWs(wsAna);
    final desafioAna = await publicarProtegidoRechazado(clienteAna, protegido);
    await autenticar(clienteAna, ana, desafioAna);
    clienteAna.enviar(['EVENT', protegido.toJson()]);
    var ok = await clienteAna.siguiente();
    print('protegido por su autor autenticado -> $ok');
    expect(ok[0], 'OK');
    expect(ok[2], isTrue, reason: '$ok');
    expect(almacen.cantidad, 1);
    expect(
        almacen.consultar([
          Filter({
            'ids': [protegido.id]
          })
        ]).map((e) => e.id),
        [protegido.id]);

    // Repost kind 6 embebiendo el protegido: rechazado, no se guarda.
    final repost = Event.create(beto,
        kind: 6,
        content: jsonEncode(protegido.toJson()),
        tags: [
          ['e', protegido.id]
        ]);
    clienteBeto.enviar(['EVENT', repost.toJson()]);
    ok = await clienteBeto.siguiente();
    print('repost con protegido embebido -> $ok');
    expect(ok[0], 'OK');
    expect(ok[2], isFalse);
    expect(ok[3], contains('NIP-70'));
    expect(almacen.cantidad, 1);

    // Control: nota común sin auth y su repost embebido sí entran.
    final comun = Event.create(ana, kind: 1, content: 'nota común');
    anon.enviar(['EVENT', comun.toJson()]);
    ok = await anon.siguiente();
    expect(ok[2], isTrue, reason: '$ok');
    final repostComun =
        Event.create(beto, kind: 6, content: jsonEncode(comun.toJson()), tags: [
      ['e', comun.id]
    ]);
    clienteBeto.enviar(['EVENT', repostComun.toJson()]);
    ok = await clienteBeto.siguiente();
    print('repost común -> $ok');
    expect(ok[2], isTrue, reason: '$ok');
    expect(almacen.cantidad, 3);

    final http = HttpClient();
    final respuesta =
        await (await http.get('127.0.0.1', relay.puerto, '/')).close();
    final info = jsonDecode(await respuesta.transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(70));

    await wsAnon.close();
    await wsBeto.close();
    await wsAna.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
