/// El desafío AUTH es por conexión y se reusa: cada pedido que
/// exige auth (REQ/COUNT kinds[1059]) re-manda el mismo, no
/// genera uno nuevo ni pisa el que el cliente ya está firmando
/// (banco/bench_desafio_auth.py). Otra conexión recibe otro.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('desafío AUTH estable por conexión', () async {
    final dir = await Directory.systemTemp.createTemp('relay_desafio_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final url = 'ws://127.0.0.1:${relay.puerto}';
    final ws = await WebSocket.connect(url);
    final cliente = ClienteWs(ws);

    Future<String> pedirDesafio(List<dynamic> mensaje) async {
      cliente.enviar(mensaje);
      final auth = await cliente.siguiente();
      expect(auth[0], 'AUTH', reason: '$auth');
      final cerrado = await cliente.siguiente();
      expect(cerrado[0], 'CLOSED', reason: '$cerrado');
      return auth[1] as String;
    }

    final primero = await pedirDesafio([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    expect(primero.length, 64);
    // COUNT y otro REQ que exigen auth re-mandan el mismo.
    expect(
        await pedirDesafio([
          'COUNT',
          'c1',
          {
            'kinds': [1059]
          }
        ]),
        primero);
    expect(
        await pedirDesafio([
          'REQ',
          'dm2',
          {
            'kinds': [4]
          }
        ]),
        primero);

    // Firmar con el primer desafío autentica igual.
    final ana = ClavesNostr.generar();
    cliente.enviar([
      'AUTH',
      Evento.crear(ana, kind: 22242, content: '', tags: [
        ['relay', 'ws://127.0.0.1'],
        ['challenge', primero],
      ]).aJson()
    ]);
    final ok = await cliente.siguiente();
    expect(ok[0], 'OK', reason: '$ok');
    expect(ok[2], isTrue, reason: '$ok');

    // Otra conexión: desafío distinto.
    final ws2 = await WebSocket.connect(url);
    final cliente2 = ClienteWs(ws2);
    cliente2.enviar([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    final otro = await cliente2.siguiente();
    expect(otro[0], 'AUTH', reason: '$otro');
    expect(otro[1], isNot(primero));
    await cliente2.siguiente(); // CLOSED

    await ws.close();
    await ws2.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
