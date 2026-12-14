/// Test NIP-40 por WebSocket: expirado no entra, tag mal formado
/// no entra, el que vence deja de servirse y se purga de SQLite,
/// el sin expiración queda, y NIP-11 declara 40.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/expiracion.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('NIP-40: expiración por tag expiration', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip40_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);
    final autor = ClavesNostr.generar();
    int ahora() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var sub = 0;

    Future<List<dynamic>> publicar(Evento e) async {
      cliente.enviar(['EVENT', e.aJson()]);
      final ok = await cliente.siguiente();
      print('OK kind=${e.kind} tags=${e.tags} -> $ok');
      expect(ok[0], 'OK');
      expect(ok[1], e.id);
      return ok;
    }

    Future<List<String>> pedirIds() async {
      final id = 'sub${sub++}';
      cliente.enviar([
        'REQ',
        id,
        {
          'kinds': [1]
        }
      ]);
      final ids = <String>[];
      while (true) {
        final m = await cliente.siguiente();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT');
        ids.add((m[2] as Map)['id'] as String);
      }
      cliente.enviar(['CLOSE', id]);
      return ids;
    }

    // Parseo: sin tag no expira; en el segundo exacto todavía vive.
    final sinTag = Evento.crear(autor, kind: 1, content: 'eterna');
    expect(Expiracion.desdeEvento(sinTag).timestamp, isNull);
    final vence = ahora() + 2;
    final efimera =
        Evento.crear(autor, kind: 1, content: 'vence pronto', tags: [
      ['expiration', '$vence']
    ]);
    expect(Expiracion.desdeEvento(efimera).expiradoEn(vence), isFalse);
    expect(Expiracion.desdeEvento(efimera).expiradoEn(vence + 1), isTrue);

    // Ya expirado al publicar: rechazado y no se sirve.
    final muerta = Evento.crear(autor, kind: 1, content: 'ya venció', tags: [
      ['expiration', '${ahora() - 10}']
    ]);
    final okMuerta = await publicar(muerta);
    expect(okMuerta[2], isFalse);
    expect(okMuerta[3], contains('expirado'));

    // Tag mal formado: rechazado.
    final rota = Evento.crear(autor, kind: 1, content: 'tag roto', tags: [
      ['expiration', 'mañana']
    ]);
    final okRota = await publicar(rota);
    expect(okRota[2], isFalse);
    expect(okRota[3], contains('mal formado'));

    // Viva con expiración futura + eterna: se sirven las dos.
    expect((await publicar(efimera))[2], isTrue);
    expect((await publicar(sinTag))[2], isTrue);
    expect(await pedirIds(), containsAll([efimera.id, sinTag.id]));
    expect(almacen.cantidad, 2);

    // Pasado el vencimiento: REQ ya no la sirve y SQLite la purgó.
    final esperaMs =
        (vence + 1) * 1000 - DateTime.now().millisecondsSinceEpoch + 300;
    if (esperaMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: esperaMs));
    }
    expect(await pedirIds(), [sinTag.id]);
    expect(almacen.cantidad, 1, reason: 'expirada purgada de SQLite');

    // Re-publicar la vencida tampoco entra.
    expect((await publicar(efimera))[2], isFalse);

    // NIP-11 declara 40 (y 11, que ya servía sin declarar).
    final http = HttpClient();
    final pedido =
        await http.getUrl(Uri.parse('http://127.0.0.1:${relay.puerto}/'));
    pedido.headers.set('Accept', 'application/nostr+json');
    final respuesta = await pedido.close();
    final info = jsonDecode(await utf8.decodeStream(respuesta)) as Map;
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], containsAll([1, 9, 11, 40]));
    expect(respuesta.headers.value('access-control-allow-origin'), '*');
    http.close();

    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
