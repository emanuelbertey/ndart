/// Test NIP-45 por WebSocket: COUNT exacto por kind/autor/tag,
/// OR entre filtros sin duplicar, `limit` no recorta, rechazo con
/// CLOSED, no es suscripción (no difunde en vivo ni consume cupo)
/// y NIP-11 declara 45.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('NIP-45: conteo exacto con COUNT', () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip45_test');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    var q = 0;

    Future<void> publicar(Event e) async {
      cliente.enviar(['EVENT', e.toJson()]);
      final ok = await cliente.siguiente();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
    }

    Future<int> contar(List<Map<String, dynamic>> filtros) async {
      final id = 'q${q++}';
      cliente.enviar(['COUNT', id, ...filtros]);
      final m = await cliente.siguiente();
      print('COUNT $filtros -> $m');
      expect(m[0], 'COUNT');
      expect(m[1], id);
      expect((m[2] as Map)['approximate'], isFalse);
      return (m[2] as Map)['count'] as int;
    }

    // Vacío: cero, no error.
    expect(
        await contar([
          {
            'kinds': [1]
          }
        ]),
        0);

    final nota1 = Event.create(ana, kind: 1, content: 'uno', tags: [
      ['t', 'mate']
    ]);
    final nota2 = Event.create(ana, kind: 1, content: 'dos');
    final nota3 = Event.create(beto, kind: 1, content: 'tres', tags: [
      ['t', 'mate']
    ]);
    final reaccion = Event.create(beto, kind: 7, content: '+', tags: [
      ['e', nota1.id],
      ['p', ana.publicKey],
    ]);
    for (final e in [nota1, nota2, nota3, reaccion]) {
      await publicar(e);
    }

    expect(
        await contar([
          {
            'kinds': [1]
          }
        ]),
        3);
    expect(
        await contar([
          {
            'kinds': [7],
            '#e': [nota1.id]
          }
        ]),
        1,
        reason: 'reacciones a la nota (caso típico NIP-45)');
    expect(
        await contar([
          {
            'authors': [ana.publicKey]
          }
        ]),
        2);
    expect(
        await contar([
          {
            '#t': ['mate']
          }
        ]),
        2);
    // OR entre filtros sin duplicar: nota1 matchea los dos.
    expect(
        await contar([
          {
            'kinds': [1]
          },
          {
            'authors': [ana.publicKey]
          },
        ]),
        3);
    // limit acota eventos devueltos en REQ, no el total contado.
    expect(
        await contar([
          {
            'kinds': [1],
            'limit': 1
          }
        ]),
        3);
    expect(
        await contar([
          {
            'kinds': [9999]
          }
        ]),
        0);

    // Lo expirado (NIP-40) no se cuenta: ni entra al publicar.
    final muerta = Event.create(ana, kind: 1, content: 'vencida', tags: [
      ['expiration', '${DateTime.now().millisecondsSinceEpoch ~/ 1000 - 10}']
    ]);
    cliente.enviar(['EVENT', muerta.toJson()]);
    expect((await cliente.siguiente())[2], isFalse);
    expect(
        await contar([
          {
            'kinds': [1]
          }
        ]),
        3);

    // Rechazos: CLOSED con el query id, como manda la NIP.
    cliente.enviar([
      'COUNT',
      'malo',
      {
        'kinds': ['uno']
      }
    ]);
    final cerrado = await cliente.siguiente();
    print('COUNT inválido -> $cerrado');
    expect(cerrado[0], 'CLOSED');
    expect(cerrado[1], 'malo');
    cliente.enviar([
      'COUNT',
      'muchos',
      for (var i = 0; i < 11; i++)
        {
          'kinds': [1]
        },
    ]);
    expect((await cliente.siguiente())[0], 'CLOSED');

    // No es suscripción: publicar después no empuja EVENT a este
    // cliente (el próximo mensaje es el OK de su publicación) y
    // más COUNT que el cupo de suscripciones (20) siguen andando.
    for (var i = 0; i < 25; i++) {
      expect(
          await contar([
            {
              'kinds': [1]
            }
          ]),
          3);
    }
    await publicar(Event.create(ana, kind: 1, content: 'cuatro'));
    expect(
        await contar([
          {
            'kinds': [1]
          }
        ]),
        4);

    // Tag común + resto raro: contar maneja desde el resto y
    // prueba el tag por PK (conteos_sqlite.dart _dondePorResto);
    // el resultado es el mismo que materializando los ids.
    for (var i = 0; i < 8; i++) {
      await publicar(Event.create(beto, kind: 1, content: 'mate $i', tags: [
        ['t', 'mate']
      ]));
    }
    await publicar(Event.create(ana, kind: 1, content: 'doble', tags: [
      ['t', 'mate'],
      ['t', 'yerba'],
    ]));
    expect(
        await contar([
          {
            'kinds': [7],
            '#t': ['mate']
          }
        ]),
        0,
        reason: 'resto vacío con tag común');
    expect(
        await contar([
          {
            'authors': [ana.publicKey],
            '#t': ['mate']
          }
        ]),
        2,
        reason: 'autor raro con tag común');
    expect(
        await contar([
          {
            'authors': [ana.publicKey],
            '#t': ['mate', 'yerba']
          }
        ]),
        2,
        reason: 'evento con dos valores aceptados cuenta una vez');
    expect(
        await contar([
          {
            'kinds': [7],
            '#t': ['mate'],
            '#p': [ana.publicKey]
          }
        ]),
        0,
        reason: 'dos letras con resto raro');
    expect(
        await contar([
          {
            '#t': ['mate']
          }
        ]),
        11,
        reason: 'control denso sin resto');

    // Varios filtros: cada uno elige su lado igual que solo
    // (conteos_sqlite.dart _dondeFiltros) y el OR no duplica.
    expect(
        await contar([
          {
            'kinds': [7],
            '#t': ['mate']
          },
          {
            'kinds': [7],
            '#t': ['yerba']
          },
        ]),
        0,
        reason: 'multifiltro con resto vacío y tags comunes');
    expect(
        await contar([
          {
            'authors': [ana.publicKey],
            '#t': ['mate']
          },
          {
            'authors': [ana.publicKey],
            '#t': ['yerba']
          },
        ]),
        2,
        reason: 'multifiltro autor raro, sin duplicar entre filtros');
    expect(
        await contar([
          {
            'kinds': [7],
            '#t': ['mate']
          },
          {'search': 'mate'},
        ]),
        8,
        reason: 'multifiltro mezcla resto raro con search FTS');

    // NIP-11 declara 45.
    final http = HttpClient();
    final pedido =
        await http.getUrl(Uri.parse('http://127.0.0.1:${relay.puerto}/'));
    final respuesta = await pedido.close();
    final info = jsonDecode(await utf8.decodeStream(respuesta)) as Map;
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], containsAll([1, 9, 11, 40, 45]));
    http.close();

    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
