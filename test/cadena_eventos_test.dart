/// Cadena de procesamiento de EVENT acotada: el duplicado
/// exacto saltea el pool de verificación y entraba directo a
/// la cadena sin tope, así que inundar duplicados caros desde
/// muchas conexiones acumulaba trabajo y eventos retenidos sin
/// límite (banco/bench_duplicado_cadena.py). Ahora
/// encadenarEvento rechaza al llegar al tope y vuelve a
/// aceptar cuando la cadena drena, sin perder el orden.
import 'dart:async';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/sesion.dart';
import 'package:test/test.dart';

void main() {
  test('la cadena rechaza al llegar al tope y acepta al drenar', () async {
    final dir = await Directory.systemTemp.createTemp('relay_cadena');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final sesion =
        Sesion(almacen, trabajadoresVerificacion: 0, topeCadenaEventos: 3);
    final porton = Completer<void>();
    final orden = <int>[];
    // Tres trabajos: el primero bloquea la cadena, los otros
    // dos esperan detrás. El cuarto no entra.
    expect(sesion.encadenarEvento(() async {
      await porton.future;
      orden.add(0);
    }), isTrue);
    expect(sesion.encadenarEvento(() async => orden.add(1)), isTrue);
    expect(sesion.encadenarEvento(() async => orden.add(2)), isTrue);
    expect(sesion.enCadenaEventos, 3);
    expect(sesion.encadenarEvento(() async => orden.add(99)), isFalse);
    expect(sesion.enCadenaEventos, 3);
    // Al drenar, el orden de llegada se mantiene y hay lugar.
    porton.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(orden, [0, 1, 2]);
    expect(sesion.enCadenaEventos, 0);
    expect(sesion.encadenarEvento(() async => orden.add(3)), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(orden, [0, 1, 2, 3]);
    expect(sesion.enCadenaEventos, 0);
    almacen.cerrar();
    await dir.delete(recursive: true);
  });

  test('el duplicado solo ocupa la mitad; el nuevo entra igual', () async {
    final dir = await Directory.systemTemp.createTemp('relay_cadena_dup');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final sesion =
        Sesion(almacen, trabajadoresVerificacion: 0, topeCadenaEventos: 4);
    final porton = Completer<void>();
    // Dos duplicados llenan su mitad (tope 4 ~/ 2).
    expect(
        sesion.encadenarEvento(() => porton.future, esDuplicado: true), isTrue);
    expect(sesion.encadenarEvento(() async {}, esDuplicado: true), isTrue);
    expect(sesion.encadenarEvento(() async {}, esDuplicado: true), isFalse);
    // La otra mitad sigue libre para eventos nuevos.
    expect(sesion.encadenarEvento(() async {}), isTrue);
    expect(sesion.encadenarEvento(() async {}), isTrue);
    expect(sesion.encadenarEvento(() async {}), isFalse);
    porton.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sesion.enCadenaEventos, 0);
    almacen.cerrar();
    await dir.delete(recursive: true);
  });

  test('un trabajo que revienta no deja el contador trabado', () async {
    final dir = await Directory.systemTemp.createTemp('relay_cadena_err');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final sesion =
        Sesion(almacen, trabajadoresVerificacion: 0, topeCadenaEventos: 1);
    expect(
        sesion.encadenarEvento(() async => throw StateError('boom')), isTrue);
    expect(sesion.encadenarEvento(() async {}), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sesion.enCadenaEventos, 0);
    expect(sesion.encadenarEvento(() async {}), isTrue);
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
