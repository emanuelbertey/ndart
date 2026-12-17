/// Test NIP-42 por WebSocket: pedir 1059 sin auth dispara
/// desafío AUTH + CLOSED auth-required; responder kind 22242
/// firmado con challenge+relay autentica; challenge falso y
/// AUTH vencido se rechazan. NIP-11 declara 42.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

Event auth(ClavesNostr claves, String desafio, {int? createdAt}) =>
    Event.create(claves, kind: 22242, content: '', createdAt: createdAt, tags: [
      ['relay', 'ws://127.0.0.1'],
      ['challenge', desafio],
    ]);

void main() {
  test('NIP-42: autenticación con desafío', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip42_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);
    final ana = ClavesNostr.generar();

    // Sin auth: desafío + CLOSED auth-required.
    cliente.enviar([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    final desafioMsg = await cliente.siguiente();
    print('desafío -> $desafioMsg');
    expect(desafioMsg[0], 'AUTH');
    final desafio = desafioMsg[1] as String;
    expect(desafio.length, 64);
    final cerrado = await cliente.siguiente();
    expect(cerrado[0], 'CLOSED');
    expect(cerrado[2], startsWith('auth-required:'));

    // Challenge falso: OK false.
    cliente.enviar(['AUTH', auth(ana, '00' * 32).toJson()]);
    var ok = await cliente.siguiente();
    print('auth falso -> $ok');
    expect(ok[0], 'OK');
    expect(ok[2], isFalse);

    // Vencido: OK false.
    final vencido = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3600;
    cliente.enviar(['AUTH', auth(ana, desafio, createdAt: vencido).toJson()]);
    ok = await cliente.siguiente();
    expect(ok[2], isFalse, reason: '$ok');

    // Correcto: OK true y ya puede pedir 1059 (vacío, EOSE).
    cliente.enviar(['AUTH', auth(ana, desafio).toJson()]);
    ok = await cliente.siguiente();
    print('auth bueno -> $ok');
    expect(ok[2], isTrue, reason: '$ok');
    cliente.enviar([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');

    final http = HttpClient();
    final respuesta =
        await (await http.get('127.0.0.1', relay.puerto, '/')).close();
    final info = jsonDecode(await respuesta.transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(42));

    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
