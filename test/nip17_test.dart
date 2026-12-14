/// Test NIP-17 por WebSocket: kind 1059 (gift wrap) solo se
/// sirve a su destinatario autenticado (NIP-42): ni en REQ
/// amplio, ni en COUNT, ni en difusión en vivo, ni a otro
/// usuario autenticado. NIP-11 declara 17.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';
import 'nip42_test.dart' show auth;

void main() {
  test('NIP-17: 1059 solo para su destinatario autenticado', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip17_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ana = ClavesNostr.generar(); // destinataria
    final beto = ClavesNostr.generar(); // tercero
    final envoltorio = ClavesNostr.generar(); // clave descartable

    Future<ClienteWs> conectar() async =>
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
    final pub = await conectar();
    final lectorAna = await conectar();
    final lectorBeto = await conectar();
    final anonimo = await conectar();

    // Contenido distinto por wrap: con la misma clave descartable,
    // tags y contenido, dos wraps en el mismo segundo dan el mismo
    // id y el segundo entra como duplicado sin difusión en vivo
    // (flaky que apareció al andar el relay más rápido).
    Evento wrap(String para,
            [String contenido =
                'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA']) =>
        Evento.crear(envoltorio, kind: 1059, content: contenido, tags: [
          ['p', para]
        ]);

    Future<void> publicar(ClienteWs c, Evento e) async {
      c.enviar(['EVENT', e.aJson()]);
      expect((await c.siguiente())[2], isTrue);
    }

    Future<List<String>> pedir(
        ClienteWs c, String id, Map<String, dynamic> filtro) async {
      c.enviar(['REQ', id, filtro]);
      final ids = <String>[];
      while (true) {
        final m = await c.siguiente();
        if (m[0] == 'AUTH') continue; // desafío NIP-42
        if (m[0] == 'EOSE') break;
        if (m[0] == 'CLOSED') return ['CLOSED:${m[2]}'];
        ids.add((m[2] as Map)['id'] as String);
      }
      c.enviar(['CLOSE', id]);
      return ids;
    }

    Future<void> autenticar(ClienteWs c, ClavesNostr claves) async {
      c.enviar([
        'REQ',
        'auth',
        {
          'kinds': [1059]
        }
      ]);
      final desafio = (await c.siguiente())[1] as String;
      await c.siguiente(); // CLOSED auth-required
      c.enviar(['AUTH', auth(claves, desafio).aJson()]);
      expect((await c.siguiente())[2], isTrue);
    }

    final dm1 = wrap(ana.publica);
    await publicar(pub, dm1);

    // Anónimo: ni pidiendo 1059 ni con filtro amplio lo ve.
    expect(
        await pedir(anonimo, 'a1', {
          'kinds': [1059]
        }),
        [startsWith('CLOSED:auth-required:')]);
    expect(await pedir(anonimo, 'a2', {}), isEmpty);

    // Beto autenticado pero no destinatario: no lo ve.
    await autenticar(lectorBeto, beto);
    expect(
        await pedir(lectorBeto, 'b1', {
          'kinds': [1059]
        }),
        isEmpty);

    // Ana autenticada: lo ve; COUNT también solo para ella.
    await autenticar(lectorAna, ana);
    expect(
        await pedir(lectorAna, 'd1', {
          'kinds': [1059]
        }),
        [dm1.id]);
    lectorAna.enviar([
      'COUNT',
      'c1',
      {
        'kinds': [1059]
      }
    ]);
    final conteo = await lectorAna.siguiente();
    expect((conteo[2] as Map)['count'], 1);
    lectorBeto.enviar([
      'COUNT',
      'c2',
      {
        'kinds': [1059]
      }
    ]);
    expect(((await lectorBeto.siguiente())[2] as Map)['count'], 0);

    // Difusión en vivo: suscriptos ambos, solo Ana lo recibe.
    lectorAna.enviar([
      'REQ',
      'vivo-ana',
      {
        'kinds': [1059]
      }
    ]);
    expect((await lectorAna.siguiente())[0], 'EVENT'); // dm1 guardado
    expect((await lectorAna.siguiente())[0], 'EOSE');
    lectorBeto.enviar([
      'REQ',
      'vivo-beto',
      {
        'kinds': [1059]
      }
    ]);
    expect((await lectorBeto.siguiente())[0], 'EOSE');
    final dm2 = wrap(ana.publica,
        'AgEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
    await publicar(pub, dm2);
    final enVivo = await lectorAna.siguiente();
    expect(enVivo[0], 'EVENT');
    expect((enVivo[2] as Map)['id'], dm2.id);
    // Beto no recibió nada: su próximo mensaje es respuesta a REQ.
    expect(
        await pedir(lectorBeto, 'b2', {
          'kinds': [1]
        }),
        isEmpty);

    final http = HttpClient();
    final respuesta =
        await (await http.get('127.0.0.1', relay.puerto, '/')).close();
    final info = jsonDecode(await respuesta.transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(17));

    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
