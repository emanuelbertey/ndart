/// La firma de afuera pasa por el cache id+sig de
/// event.dart: repetir el mismo evento con firma inválida
/// —o el mismo efímero válido, que no se guarda— no vuelve
/// a pagar Schnorr en el pool (banco/bench_firma_repetida.py).
/// Antes solo sembraban el cache las firmas embebidas.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

String _basura(String semilla) =>
    sha256.convert(utf8.encode(semilla)).toString() * 2;

Future<ClienteWs> _levantar() async {
  final dir = await Directory.systemTemp.createTemp('firma_repetida');
  final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
  final relay = RelayNostr(almacen,
      trabajadoresVerificacion: 2, colaVerificacion: 64);
  await relay.escuchar(puerto: 0);
  addTearDown(() async {
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
  return ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.puerto}'));
}

void main() {
  test('misma firma inválida: se siembra el cache y se rechaza igual',
      () async {
    final c = await _levantar();
    final autor = ClavesNostr.generar();
    final nota = Event.create(autor, kind: 1, content: 'firma repetida mala');
    final malo = Event(
        id: nota.id,
        pubkey: nota.pubkey,
        createdAt: nota.createdAt,
        kind: nota.kind,
        tags: nota.tags,
        content: nota.content,
        sig: _basura('repetida-mala'));
    expect(Event.signatureInCache(malo.id, malo.sig), isNull);
    for (var i = 0; i < 3; i++) {
      c.enviar(['EVENT', malo.toJson()]);
      final ok = await c.siguiente();
      expect(ok[0], 'OK');
      expect(ok[1], malo.id);
      expect(ok[2], isFalse, reason: '$ok');
      expect(ok[3], contains('firma Schnorr no verifica'));
    }
    // El resultado del pool quedó en el cache: la repetición
    // ya no ocupa un lugar de la cola de verificación.
    expect(Event.signatureInCache(malo.id, malo.sig), isFalse);
  });

  test('mismo efímero válido repetido: OK siempre y cache sembrado',
      () async {
    final c = await _levantar();
    final autor = ClavesNostr.generar();
    final efimero =
        Event.create(autor, kind: 20001, content: 'efimero repetido');
    expect(Event.signatureInCache(efimero.id, efimero.sig), isNull);
    for (var i = 0; i < 3; i++) {
      c.enviar(['EVENT', efimero.toJson()]);
      final ok = await c.siguiente();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
    }
    expect(Event.signatureInCache(efimero.id, efimero.sig), isTrue);
  });
}
