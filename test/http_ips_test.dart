/// Poda amortizada de cubetas HTTP por IP: al pasar 4.096 IPs
/// cada pedido escaneaba el mapa entero buscando inactivas, y
/// rotando IPs (banco/bench_http_ips.py) ese escaneo O(n) por
/// GET competía con los REQ honestos en el hilo principal.
/// Ahora se escanea a lo sumo una vez por segundo; podar tarde
/// no cambia decisiones (cubeta recargada = cubeta nueva).
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/sesion.dart';
import 'package:test/test.dart';

void main() {
  test('la poda de cubetas HTTP se amortiza y al final poda', () async {
    final dir = await Directory.systemTemp.createTemp('relay_http_ips');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    // Inactividad = ráfaga/porSegundo = 2 s. Con 20 ms (2/100)
    // el test era una carrera: llenar 5.000 IPs con un expect
    // por vuelta tarda más que eso en una VM cargada, la poda
    // amortizada corría en pleno llenado y borraba las primeras
    // (quedaban 1.764-4.086, no >4.096). Con 2 s el llenado
    // entra entero y la poda final solo espera ese plazo.
    final sesion = Sesion(almacen,
        trabajadoresVerificacion: 0, rafagaHttp: 2, httpPorSegundo: 1);
    for (var i = 0; i < 5000; i++) {
      expect(sesion.permitirHttp('10.${i >> 8}.${i & 255}.1'), isTrue);
    }
    final trasLlenar = sesion.cantidadCubetasHttp;
    expect(trasLlenar, greaterThan(4096));

    // Recién llenado: ninguna cubeta llegó a los 2 s de
    // inactividad, así que aunque toque escanear no sale
    // ninguna; la IP nueva se suma.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sesion.permitirHttp('10.250.0.1'), isTrue);
    expect(sesion.cantidadCubetasHttp, trasLlenar + 1);

    // Pasados los 2 s de inactividad (y el segundo de
    // amortización desde la última poda), el próximo pedido
    // sí poda: quedan solo las IPs recientes.
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    expect(sesion.permitirHttp('10.251.0.1'), isTrue);
    expect(sesion.cantidadCubetasHttp, lessThan(10));

    // Y la cubeta de una IP conocida sigue limitando igual:
    // ráfaga 2, el tercero seguido no entra.
    expect(sesion.permitirHttp('10.252.0.1'), isTrue);
    expect(sesion.permitirHttp('10.252.0.1'), isTrue);
    expect(sesion.permitirHttp('10.252.0.1'), isFalse);

    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
