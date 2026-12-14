/// Primer test WS: levanta el relay en puerto efímero, publica un
/// evento firmado por WebSocket, lo pide con REQ, verifica EVENT+EOSE
/// y que persiste en SQLite reabriendo la base.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/claves.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('publicar por WS, leer con REQ y persistir en SQLite', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nostr_test');
    final rutaDb = '${dir.path}/relay.db';
    var almacen = AlmacenSqlite.abrir(rutaDb);
    var relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0); // efímero
    final puerto = relay.puerto;
    print('relay de test en ws://127.0.0.1:$puerto  sqlite=$rutaDb');

    final claves = ClavesNostr.generar();
    final evento = Evento.crear(
      claves,
      kind: 1,
      content: 'hola desde el primer test WS',
      tags: [
        ['t', 'test'],
      ],
    );
    expect(evento.validar(), isNull, reason: 'firma BIP-340 válida');

    final ws = await WebSocket.connect('ws://127.0.0.1:$puerto');
    final cliente = ClienteWs(ws);

    // Publicar.
    cliente.enviar(['EVENT', evento.aJson()]);
    final ok = await cliente.siguiente();
    print('respuesta a EVENT: $ok');
    expect(ok[0], 'OK');
    expect(ok[1], evento.id);
    expect(ok[2], isTrue);

    // Evento con firma rota: rechazado.
    final roto = Evento(
      id: evento.id,
      pubkey: evento.pubkey,
      createdAt: evento.createdAt,
      kind: 1,
      tags: const [],
      content: 'contenido cambiado sin refirmar',
      sig: evento.sig,
    );
    cliente.enviar(['EVENT', roto.aJson()]);
    final okRoto = await cliente.siguiente();
    print('respuesta a EVENT roto: $okRoto');
    expect(okRoto[0], 'OK');
    expect(okRoto[2], isFalse);

    // Pedir con REQ por autor.
    cliente.enviar([
      'REQ',
      'sub1',
      {
        'authors': [claves.publica],
        'kinds': [1],
      },
    ]);
    final recibido = await cliente.siguiente();
    print('respuesta a REQ: ${recibido[0]} ${recibido[1]}');
    expect(recibido[0], 'EVENT');
    expect(recibido[1], 'sub1');
    expect((recibido[2] as Map)['id'], evento.id);
    expect((recibido[2] as Map)['content'],
        'hola desde el primer test WS');
    final eose = await cliente.siguiente();
    print('cierre de REQ: $eose');
    expect(eose, ['EOSE', 'sub1', ['finish']]); // NIP-67

    await ws.close();
    await relay.detener();
    almacen.cerrar();

    // Persistencia: reabrir SQLite y el evento sigue.
    almacen = AlmacenSqlite.abrir(rutaDb);
    expect(almacen.cantidad, 1);
    relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws2 = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente2 = ClienteWs(ws2);
    cliente2.enviar([
      'REQ',
      'sub2',
      {
        '#t': ['test'],
      },
    ]);
    final trasReabrir = await cliente2.siguiente();
    print('tras reabrir SQLite: ${trasReabrir[0]} '
        '${(trasReabrir[2] as Map)['content']}');
    expect((trasReabrir[2] as Map)['id'], evento.id);
    expect(await cliente2.siguiente(), ['EOSE', 'sub2', ['finish']]);

    await ws2.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
