/// Tope de pubkeys autenticadas por conexión (NIP-42): el
/// desafío se reusa y sin tope una conexión autenticaba claves
/// nuevas a 20/s para siempre, y cada REQ pagaba ordenar/unir
/// ese conjunto y un IN con 2 parámetros por pubkey
/// (banco/bench_auth_muchas.py: 40 aceptadas en 99 ms).
/// Entran maxAuthenticatedPerConnection, la siguiente se rechaza
/// y re-autenticar una ya autenticada sigue andando.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/limites.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

Event auth(NostrKeys claves, String desafio) =>
    Event.create(claves, kind: 22242, content: '', tags: [
      ['relay', 'ws://127.0.0.1'],
      ['challenge', desafio],
    ]);

void main() {
  test('AUTH: tope de pubkeys por conexión', () async {
    final dir = await Directory.systemTemp.createTemp('relay_auth_muchas');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);

    cliente.enviar([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    final desafio = (await cliente.siguiente())[1] as String;
    expect((await cliente.siguiente())[0], 'CLOSED');

    final claves = [
      for (var i = 0; i <= maxAuthenticatedPerConnection; i++)
        NostrKeys.generate()
    ];
    for (var i = 0; i < maxAuthenticatedPerConnection; i++) {
      cliente.enviar(['AUTH', auth(claves[i], desafio).toJson()]);
      final ok = await cliente.siguiente();
      expect(ok[2], isTrue, reason: 'AUTH $i: $ok');
    }
    // La siguiente clave nueva no entra.
    cliente.enviar(
        ['AUTH', auth(claves[maxAuthenticatedPerConnection], desafio).toJson()]);
    final ok = await cliente.siguiente();
    print('AUTH de más -> $ok');
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('$maxAuthenticatedPerConnection'));
    // Re-autenticar una ya autenticada no consume cupo.
    cliente.enviar(['AUTH', auth(claves.first, desafio).toJson()]);
    expect((await cliente.siguiente())[2], isTrue);
    // Y la conexión sigue sirviendo pedidos autenticados.
    cliente.enviar([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');

    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
