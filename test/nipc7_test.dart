/// Test NIP-C7 por WebSocket: chat kind 9 entre usuarios,
/// respuesta con tag q, historial kinds[9], filtro #q (respuestas
/// a un padre), filtro #h (canal), difusión en vivo, rechazo de
/// kind 9 vacío y de tag q mal formado, declaración C7 en NIP-11.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('NIP-C7: chat kind 9 con respuestas q y canal h', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nipc7_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final url = 'ws://127.0.0.1:${relay.puerto}';
    final ana = ClienteWs(await WebSocket.connect(url));
    final beto = ClienteWs(await WebSocket.connect(url));
    final clavesAna = ClavesNostr.generar();
    final clavesBeto = ClavesNostr.generar();

    Future<List<dynamic>> publicar(ClienteWs c, Evento e) async {
      c.enviar(['EVENT', e.aJson()]);
      return c.siguiente();
    }

    Future<List<Map>> pedir(ClienteWs c, String id, Map filtro) async {
      c.enviar(['REQ', id, filtro]);
      final eventos = <Map>[];
      while (true) {
        final m = await c.siguiente();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT', reason: '$m');
        eventos.add(m[2] as Map);
      }
      c.enviar(['CLOSE', id]);
      return eventos;
    }

    // Beto escucha el chat en vivo, solo kind 9 del canal general.
    beto.enviar([
      'REQ',
      'chat',
      {
        'kinds': [9],
        '#h': ['general']
      }
    ]);
    expect((await beto.siguiente())[0], 'EOSE');

    final hola = Evento.crear(clavesAna,
        kind: 9, content: 'hola chat', tags: [
      ['h', 'general']
    ]);
    expect((await publicar(ana, hola))[2], isTrue);
    final enVivo = await beto.siguiente();
    expect(enVivo[0], 'EVENT');
    expect((enVivo[2] as Map)['content'], 'hola chat');
    print('en vivo kind 9: ${(enVivo[2] as Map)['content']}');

    // Respuesta C7: otro kind 9 citando al padre con tag q.
    final respuesta = Evento.crear(clavesBeto,
        kind: 9,
        content: 'nostr:nevent1ejemplo\nhola ana',
        tags: [
          ['h', 'general'],
          ['q', hola.id, url, clavesAna.publica],
        ]);
    // Beto también recibe su propio mensaje por la suscripción;
    // el OK y el EVENT pueden llegar en cualquier orden.
    beto.enviar(['EVENT', respuesta.aJson()]);
    final mensajes = [await beto.siguiente(), await beto.siguiente()];
    expect(mensajes.any((m) => m[0] == 'OK' && m[2] == true), isTrue,
        reason: '$mensajes');
    expect(
        mensajes.any((m) =>
            m[0] == 'EVENT' && (m[2] as Map)['id'] == respuesta.id),
        isTrue,
        reason: '$mensajes');
    print('respuesta q a ${hola.id.substring(0, 8)} aceptada y difundida');

    // Otro canal no se mezcla.
    final otro = Evento.crear(clavesAna,
        kind: 9, content: 'canal privado', tags: [
      ['h', 'privado']
    ]);
    expect((await publicar(ana, otro))[2], isTrue);

    // Historial del canal y respuestas a un padre por #q.
    final historial = await pedir(ana, 'hist', {
      'kinds': [9],
      '#h': ['general']
    });
    expect(historial.map((e) => e['content']),
        containsAll(['hola chat', 'nostr:nevent1ejemplo\nhola ana']));
    expect(historial.length, 2);
    print('historial #h=general: ${historial.map((e) => e['content'])}');

    final respuestas = await pedir(ana, 'resp', {
      'kinds': [9],
      '#q': [hola.id]
    });
    expect(respuestas.map((e) => e['id']), [respuesta.id]);
    print('filtro #q -> ${respuestas.length} respuesta');

    // Rechazos C7: vacío y q mal formado.
    final vacio = Evento.crear(clavesAna, kind: 9, content: '   ');
    final okVacio = await publicar(ana, vacio);
    expect(okVacio[2], isFalse, reason: '$okVacio');
    print('kind 9 vacío -> $okVacio');

    final qMalo = Evento.crear(clavesAna,
        kind: 9,
        content: 'respuesta rota',
        tags: [
          ['q', 'no-es-hex']
        ]);
    final okQMalo = await publicar(ana, qMalo);
    expect(okQMalo[2], isFalse, reason: '$okQMalo');
    print('tag q mal formado -> $okQMalo');

    // NIP-11: supported_nips numérico sin C7, extensión aparte.
    final http = HttpClient();
    final pedido = await http.get('127.0.0.1', relay.puerto, '/');
    final info =
        jsonDecode(await (await pedido.close()).transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']} '
        'extensiones: ${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('C7'));

    await ana.ws.close();
    await beto.ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
