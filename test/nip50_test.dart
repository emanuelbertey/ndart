/// Test NIP-50 por WebSocket: `search` filtra por contenido
/// (todos los términos, sin mayúsculas), ordena por relevancia,
/// combina con kinds/autor, difusión en vivo respeta la búsqueda,
/// search mal tipado da CLOSED y NIP-11 declara 50.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('NIP-50: búsqueda por contenido', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip50_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);
    final ana = ClavesNostr.generar();
    var q = 0;

    Future<void> publicar(Evento e) async {
      cliente.enviar(['EVENT', e.aJson()]);
      final ok = await cliente.siguiente();
      expect(ok[2], isTrue, reason: '$ok');
    }

    Future<List<String>> buscar(Map<String, dynamic> filtro) async {
      final id = 's${q++}';
      cliente.enviar(['REQ', id, filtro]);
      final contenidos = <String>[];
      while (true) {
        final m = await cliente.siguiente();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT', reason: '$m');
        contenidos.add((m[2] as Map)['content'] as String);
      }
      cliente.enviar(['CLOSE', id]);
      print('REQ $filtro -> $contenidos');
      return contenidos;
    }

    // createdAt explícitos: a igual relevancia manda el más nuevo,
    // sin depender del segundo en que corra el test.
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final nota = Evento.crear(ana,
        kind: 1, content: 'el mate amargo', createdAt: ahora - 30);
    await publicar(nota);
    await publicar(Evento.crear(ana,
        kind: 1, content: 'mate mate mate', createdAt: ahora - 20));
    await publicar(Evento.crear(ana,
        kind: 1, content: 'café con leche', createdAt: ahora - 10));
    // Reacción NIP-25 válida (e/p) cuyo contenido también se busca.
    await publicar(Evento.crear(ana,
        kind: 7,
        content: 'mate',
        tags: [
          ['e', nota.id],
          ['p', ana.publica],
          ['k', '1'],
        ],
        createdAt: ahora));

    // Relevancia: más apariciones primero; kind 7 también entra.
    expect(await buscar({'search': 'MATE'}),
        ['mate mate mate', 'mate', 'el mate amargo']);
    // Todos los términos (AND), sin importar mayúsculas.
    expect(await buscar({'search': 'mate amargo'}), ['el mate amargo']);
    // Combina con kinds y extensión desconocida ignorada.
    expect(
        await buscar({
          'kinds': [1],
          'search': 'include:spam mate'
        }),
        ['mate mate mate', 'el mate amargo']);
    expect(await buscar({'search': 'inexistente'}), isEmpty);
    // Comodines LIKE son literales, no patrón.
    expect(await buscar({'search': '%'}), isEmpty);

    // search mal tipado: CLOSED, no explota.
    cliente.enviar([
      'REQ',
      'malo',
      {'search': 42}
    ]);
    final cerrado = await cliente.siguiente();
    expect(cerrado[0], 'CLOSED');

    // Difusión en vivo: solo lo que coincide con la búsqueda.
    cliente.enviar([
      'REQ',
      'vivo',
      {'search': 'tereré'}
    ]);
    expect((await cliente.siguiente())[0], 'EOSE');
    await publicar(Evento.crear(ana, kind: 1, content: 'sin eso'));
    final conEso = Evento.crear(ana, kind: 1, content: 'tereré frío');
    await publicar(conEso);
    final difundido = await cliente.siguiente();
    expect(difundido[0], 'EVENT');
    expect((difundido[2] as Map)['id'], conEso.id);

    final http = HttpClient();
    final pedido = await http.get('127.0.0.1', relay.puerto, '/');
    final respuesta = await pedido.close();
    final info = jsonDecode(await respuesta.transform(utf8.decoder).join());
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(50));

    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
