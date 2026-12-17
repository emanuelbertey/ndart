/// Detrás de Caddy local todos los visitantes llegaban como
/// 127.0.0.1 y compartían el tope por IP (429 al visitante
/// 101). ipCliente toma la IP real de X-Forwarded-For solo
/// cuando quien conecta es loopback, y de la cadena la
/// última entrada, la que agregó el proxy.
library;

import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/ip_cliente.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

void main() {
  test('proxy local: se usa la IP real de X-Forwarded-For', () {
    expect(ipCliente('127.0.0.1', '203.0.113.7'), '203.0.113.7');
    expect(ipCliente('::1', '2001:db8::1'), '2001:db8::1');
  });

  test('cadena: manda la última entrada, la del proxy', () {
    // El cliente inventó 198.51.100.9; Caddy agregó la real.
    expect(ipCliente('127.0.0.1', '198.51.100.9, 203.0.113.7'), '203.0.113.7');
  });

  test('cliente directo no puede falsificar su IP', () {
    expect(ipCliente('203.0.113.7', '198.51.100.9'), '203.0.113.7');
  });

  test('sin cabecera o cabecera basura: queda la IP TCP', () {
    expect(ipCliente('127.0.0.1', null), '127.0.0.1');
    expect(ipCliente('127.0.0.1', ''), '127.0.0.1');
    expect(ipCliente('127.0.0.1', 'no-es-una-ip'), '127.0.0.1');
    expect(ipCliente(null, '203.0.113.7'), '');
  });

  test('relay tras proxy: el tope por IP es por visitante', () async {
    final dir = await Directory.systemTemp.createTemp('ip_cliente');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen,
        topeConexionesPorIp: 1,
        trabajadoresVerificacion: 1,
        colaVerificacion: 16);
    await relay.escuchar(puerto: 0);
    addTearDown(() async {
      await relay.detener();
      almacen.cerrar();
      await dir.delete(recursive: true);
    });
    Future<WebSocket> conectar(String ipReal) =>
        WebSocket.connect('ws://127.0.0.1:${relay.puerto}',
            headers: {'x-forwarded-for': ipReal});
    // Dos visitantes distintos detrás del mismo proxy local:
    // antes el segundo rebotaba 429 por compartir 127.0.0.1.
    final a = await conectar('203.0.113.7');
    final b = await conectar('203.0.113.8');
    // El mismo visitante sí choca con su propio tope de 1.
    await expectLater(conectar('203.0.113.7'), throwsA(anything));
    await a.close();
    await b.close();
  });
}
