/// Tags de una letra repetidos al guardar (sqlite_preparadas.dart):
/// se indexa una sola fila por (nombre, valor) — la PK de
/// event_tags ya descartaba el resto — pero el evento guardado
/// conserva todos sus tags tal cual vinieron.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/filtro.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('tags repetidos: una fila por valor, tags del evento intactos',
      () async {
    final dir = await Directory.systemTemp.createTemp('tags_repetidos');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);

    final tags = [
      for (var i = 0; i < 2000; i++) ['e', 'x'],
      ['e', 'y'],
      ['p', 'x'],
      ['t', 'nostr'],
      ['t', 'nostr'],
    ];
    final evento = Evento(
      id: hexDe('repetidos'),
      pubkey: hexDe('autor'),
      createdAt: 1700000000,
      kind: 1,
      tags: tags,
      content: 'nota con tags repetidos',
      sig: hexDe('sig') + hexDe('sig2'),
    );
    expect(almacen.guardar(evento), isTrue);

    // Una fila por (nombre, valor) distinto: e/x, e/y, p/x, t/nostr.
    final filas = almacen.db
        .select('SELECT name, value FROM event_tags ORDER BY name, value');
    expect(
      [for (final f in filas) '${f['name']}=${f['value']}'],
      ['e=x', 'e=y', 'p=x', 't=nostr'],
    );

    // El evento se sirve una sola vez por #e y con sus 2.004 tags.
    final servidos = almacen.consultar([
      Filtro({
        '#e': ['x']
      })
    ]);
    expect(servidos, hasLength(1));
    expect(servidos.single.tags, hasLength(tags.length));
  });
}
