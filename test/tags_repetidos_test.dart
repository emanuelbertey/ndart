/// Tags de una letra repetidos al guardar (sqlite_prepared.dart):
/// se indexa una sola fila por (nombre, valor) — la PK de
/// event_tags ya descartaba el resto — pero el evento guardado
/// conserva todos sus tags tal cual vinieron.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('tags repetidos: una fila por valor, tags del evento intactos',
      () async {
    final dir = await Directory.systemTemp.createTemp('tags_repetidos');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(almacen.close);

    final tags = [
      for (var i = 0; i < 2000; i++) ['e', 'x'],
      ['e', 'y'],
      ['p', 'x'],
      ['t', 'nostr'],
      ['t', 'nostr'],
    ];
    final evento = Event(
      id: hexDe('repetidos'),
      pubkey: hexDe('autor'),
      createdAt: 1700000000,
      kind: 1,
      tags: tags,
      content: 'nota con tags repetidos',
      sig: hexDe('sig') + hexDe('sig2'),
    );
    expect(almacen.save(evento), isTrue);

    // Una fila por (nombre, valor) distinto: e/x, e/y, p/x, t/nostr.
    final filas = almacen.db
        .select('SELECT name, value FROM event_tags ORDER BY name, value');
    expect(
      [for (final f in filas) '${f['name']}=${f['value']}'],
      ['e=x', 'e=y', 'p=x', 't=nostr'],
    );

    // El evento se sirve una sola vez por #e y con sus 2.004 tags.
    final servidos = almacen.query([
      Filter({
        '#e': ['x']
      })
    ]);
    expect(servidos, hasLength(1));
    expect(servidos.single.tags, hasLength(tags.length));
  });

  test('mas de 24 utiles: duplicados a ambos lados del umbral', () async {
    final dir = await Directory.systemTemp.createTemp('tags_umbral');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(almacen.close);

    // 30 valores distintos cruzan el umbral donde la
    // deduplicacion pasa de escaneo a set; los repetidos de
    // despues (incluido el `t` con otra capitalizacion, que
    // se indexa en minusculas) no agregan filas, y los tags
    // de nombre largo o sin valor no se indexan.
    final tags = [
      for (var i = 0; i < 30; i++) ['e', 'v$i'],
      ['e', 'v0'],
      ['e', 'v29'],
      ['t', 'Bitcoin'],
      ['t', 'BITCOIN'],
      ['p', 'v0'],
      ['alt', 'texto'],
      ['relay', 'wss://ejemplo.com'],
      ['q'],
    ];
    final evento = Event(
      id: hexDe('umbral'),
      pubkey: hexDe('autor'),
      createdAt: 1700000000,
      kind: 1,
      tags: tags,
      content: 'nota que cruza el umbral',
      sig: hexDe('sig') + hexDe('sig2'),
    );
    expect(almacen.save(evento), isTrue);

    final filas = almacen.db
        .select('SELECT name, value FROM event_tags ORDER BY name, value');
    expect(
      [for (final f in filas) '${f['name']}=${f['value']}'],
      [
        for (var i = 0; i < 30; i++) 'e=v$i',
        'p=v0',
        't=bitcoin',
      ]..sort(),
    );
  });
}
