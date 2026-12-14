/// Ritmo de upgrades WS: el tope de conexiones es de
/// concurrentes, no de ritmo, y conectar/cerrar en bucle
/// liberaba el cupo al instante — una IP forzaba 2.036
/// handshakes/s en el hilo principal (banco/bench_churn_ws.py).
/// Ahora hay cubeta por IP (ráfaga mayor que el cupo
/// concurrente, para que llenarlo de una vez siga andando) y
/// una global contra la rotación de IPs.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

void main() {
  test('churn WS: la ráfaga entra, el exceso da 429 y recarga', () async {
    final dir = await Directory.systemTemp.createTemp('relay_churn');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    // Ráfaga chica para no hacer 120 handshakes en el test;
    // recarga 2/s para ver la recuperación en ~0,5 s.
    final relay = RelayNostr(almacen, rafagaUpgrade: 3, upgradePorSegundo: 2);
    await relay.escuchar(puerto: 0);
    final url = 'ws://127.0.0.1:${relay.puerto}';
    // Conectar y cerrar libera el cupo concurrente: sin ritmo
    // esto se podía repetir sin techo.
    for (var i = 0; i < 3; i++) {
      final ws = await WebSocket.connect(url);
      await ws.close();
    }
    await expectLater(WebSocket.connect(url), throwsA(anything));
    // La cubeta recarga: pasado ~0,5 s entra de nuevo.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final ws = await WebSocket.connect(url);
    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
