/// Cadena de procesamiento de EVENT acotada: el duplicado
/// exacto saltea el pool de verificación y entraba directo a
/// la cadena sin tope, así que inundar duplicados caros desde
/// muchas conexiones acumulaba trabajo y eventos retenidos sin
/// límite (banco/bench_duplicado_cadena.py). Ahora
/// encadenarEvento rechaza al llegar al tope y vuelve a
/// aceptar cuando la cadena drena, sin perder el orden.
import 'dart:async';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/session.dart';
import 'package:test/test.dart';

void main() {
  test('la cadena rechaza al llegar al tope y acepta al drenar', () async {
    final dir = await Directory.systemTemp.createTemp('relay_cadena');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final session =
        Session(almacen, verificationWorkers: 0, eventChainCap: 3);
    final porton = Completer<void>();
    final orden = <int>[];
    // Tres trabajos: el primero bloquea la cadena, los otros
    // dos esperan detrás. El cuarto no entra.
    expect(session.enqueueEvent(() async {
      await porton.future;
      orden.add(0);
    }), isTrue);
    expect(session.enqueueEvent(() async => orden.add(1)), isTrue);
    expect(session.enqueueEvent(() async => orden.add(2)), isTrue);
    expect(session.eventsInChain, 3);
    expect(session.enqueueEvent(() async => orden.add(99)), isFalse);
    expect(session.eventsInChain, 3);
    // Al drenar, el orden de llegada se mantiene y hay lugar.
    porton.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(orden, [0, 1, 2]);
    expect(session.eventsInChain, 0);
    expect(session.enqueueEvent(() async => orden.add(3)), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(orden, [0, 1, 2, 3]);
    expect(session.eventsInChain, 0);
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('el duplicado solo ocupa la mitad; el nuevo entra igual', () async {
    final dir = await Directory.systemTemp.createTemp('relay_cadena_dup');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final session =
        Session(almacen, verificationWorkers: 0, eventChainCap: 4);
    final porton = Completer<void>();
    // Dos duplicados llenan su mitad (tope 4 ~/ 2).
    expect(
        session.enqueueEvent(() => porton.future, isDuplicate: true), isTrue);
    expect(session.enqueueEvent(() async {}, isDuplicate: true), isTrue);
    expect(session.enqueueEvent(() async {}, isDuplicate: true), isFalse);
    // La otra mitad sigue libre para eventos nuevos.
    expect(session.enqueueEvent(() async {}), isTrue);
    expect(session.enqueueEvent(() async {}), isTrue);
    expect(session.enqueueEvent(() async {}), isFalse);
    porton.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(session.eventsInChain, 0);
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('un trabajo que revienta no deja el contador trabado', () async {
    final dir = await Directory.systemTemp.createTemp('relay_cadena_err');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final session =
        Session(almacen, verificationWorkers: 0, eventChainCap: 1);
    expect(
        session.enqueueEvent(() async => throw StateError('boom')), isTrue);
    expect(session.enqueueEvent(() async {}), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(session.eventsInChain, 0);
    expect(session.enqueueEvent(() async {}), isTrue);
    almacen.close();
    await dir.delete(recursive: true);
  });
}
