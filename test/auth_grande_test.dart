/// AUTH NIP-42 gigante se rechaza antes de hashear: el legítimo
/// trae content vacío y tags relay/challenge, y uno de 110 KB
/// cobraba serialize + SHA-256 en el hilo principal por cada
/// intento (banco/bench_auth_grande.py). El tope cubre content,
/// elementos de tag gigantes y cantidad de tags; el AUTH normal
/// sigue autenticando.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/authentication.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/limites.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('authDemasiadoGrande acota content, tags y elementos', () {
    expect(
        authDemasiadoGrande('', [
          ['relay', 'ws://127.0.0.1'],
          ['challenge', 'a' * 64],
        ]),
        isFalse);
    expect(authDemasiadoGrande('x' * (maxTamanoAuth + 1), const []), isTrue);
    expect(
        authDemasiadoGrande('', [
          ['x', 'y' * (maxTamanoAuth + 1)],
        ]),
        isTrue);
    expect(
        authDemasiadoGrande('', [
          for (var i = 0; i <= maxTagsAuth; i++) ['t$i', 'v'],
        ]),
        isTrue);
    // Un solo tag con elementos vacíos sin fin también corta.
    expect(
        authDemasiadoGrande('', [
          ['x', for (var i = 0; i <= maxElementosTagsAuth; i++) ''],
        ]),
        isTrue);
  });

  test('AUTH gigante por WS se rechaza y el normal autentica', () async {
    final dir = await Directory.systemTemp.createTemp('relay_auth_grande');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);
    final ana = NostrKeys.generate();

    cliente.enviar([
      'REQ',
      'dm',
      {
        'kinds': [1059]
      }
    ]);
    final desafio = (await cliente.siguiente())[1] as String;
    await cliente.siguiente(); // CLOSED

    Event auth(String content, List<List<String>> extra) =>
        Event.create(ana, kind: 22242, content: content, tags: [
          ['relay', 'ws://127.0.0.1'],
          ['challenge', desafio],
          ...extra,
        ]);

    // Content de 20 KB con challenge correcto: OK false.
    cliente.enviar(['AUTH', auth('x' * 20000, const []).toJson()]);
    var ok = await cliente.siguiente();
    expect(ok[0], 'OK', reason: '$ok');
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('demasiado grande'), reason: '$ok');

    // Tag extra gigante: OK false igual.
    cliente.enviar([
      'AUTH',
      auth('', [
        ['x', 'y' * 20000]
      ]).toJson()
    ]);
    ok = await cliente.siguiente();
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('demasiado grande'), reason: '$ok');

    // El legítimo autentica.
    cliente.enviar(['AUTH', auth('', const []).toJson()]);
    ok = await cliente.siguiente();
    expect(ok[2], isTrue, reason: '$ok');

    // Y la librería lo rechaza sin WS también.
    expect(authReasonWithoutSignature(auth('x' * 20000, const []), desafio),
        contains('demasiado grande'));

    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
