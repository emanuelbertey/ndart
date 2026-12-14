/// Tope de registros Negentropy retenidos por conexión entre
/// todas las sesiones (limites.dart, maxRegistrosNegPorConexion):
/// sin él, 20 sesiones x 50.000 registros retenían ~109 MiB por
/// conexión (banco/bench_neg_sesiones.py).
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/negentropy.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('presupuesto negentropy por conexión: suma, reemplazo y cierre',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_neg_sesiones');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    void sembrar(int desde, int cantidad, int kind) {
      for (var i = 0; i < cantidad; i++) {
        almacen.guardar(Evento(
          id: (desde + i).toRadixString(16).padLeft(64, '0'),
          pubkey: 'a' * 64,
          createdAt: 1700000000 + desde + i,
          kind: kind,
          tags: const [],
          content: 'evento ${desde + i}',
          sig: 'b' * 128,
        ));
      }
    }

    sembrar(0, 10, 1);
    sembrar(100, 6, 2);
    // Presupuesto chico para no sembrar 50.000: 10 + 5 entran,
    // 10 + 6 no.
    final relay = RelayNostr(almacen, topeRegistrosNeg: 15);
    await relay.escuchar(puerto: 0);
    final cli =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
    final inicio = bytesAHex(Negentropy([]).initiate());

    Future<List<dynamic>> abrir(String sub, Map<String, dynamic> filtro) {
      cli.enviar(['NEG-OPEN', sub, filtro, inicio]);
      return cli.siguiente();
    }

    // Primera sesión: 10 registros retenidos.
    var m = await abrir('s1', {
      'kinds': [1]
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Segunda con 6: pasa del presupuesto (quedan 5) y el
    // NEG-ERR declara ese máximo disponible.
    m = await abrir('s2', {
      'kinds': [2]
    });
    expect(m[0], 'NEG-ERR', reason: '$m');
    expect(m[2] as String, startsWith('blocked:'));
    expect(m[3], 5);
    // La misma sesión acotada a 5 por until sí entra: total 15.
    m = await abrir('s2', {
      'kinds': [2],
      'until': 1700000104
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Presupuesto lleno: otra sesión, aunque sea chica, no entra.
    m = await abrir('s3', {
      'kinds': [2],
      'until': 1700000100
    });
    expect(m[0], 'NEG-ERR', reason: '$m');
    expect(m[3], 0);
    // Reemplazar s1 libera sus 10 antes de contar: entra igual.
    m = await abrir('s1', {
      'kinds': [1]
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Cerrar s2 libera 5: s3 con 1 registro ahora entra.
    cli.enviar(['NEG-CLOSE', 's2']);
    m = await abrir('s3', {
      'kinds': [2],
      'until': 1700000100
    });
    expect(m[0], 'NEG-MSG', reason: '$m');
    // Otra conexión tiene su propio presupuesto.
    final otra =
        ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
    otra.enviar([
      'NEG-OPEN',
      'x1',
      {
        'kinds': [1]
      },
      inicio
    ]);
    m = await otra.siguiente();
    expect(m[0], 'NEG-MSG', reason: '$m');
    await cli.ws.close();
    await otra.ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
