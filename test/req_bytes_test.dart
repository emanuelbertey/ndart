/// queryBytesWithMore (ids+bytes en una sola consulta, JSON
/// armado por concatenación en SQL) debe dar exactamente los
/// mismos eventos, en el mismo orden y con la misma pista
/// hayMas que queryWithMore (Event en Dart), incluido
/// contenido y tags con comillas, barras, controles y
/// unicode; el gate privado y la expiración se aplican
/// igual, y liveIds refleja borrados y vencidos.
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
  test('bytes en una consulta == eventos Dart, gates incluidos', () async {
    final dir = await Directory.systemTemp.createTemp('req_bytes');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final autor = hexDe('autor-bytes');
    final destinatario = hexDe('destinatario-bytes');
    final contenidos = [
      'simple',
      'comillas "dobles" y \'simples\'',
      'barra invertida \\ y \\n literal',
      'salto\nde línea\ty tab',
      'unicode ñandú 🦙 y control ',
      '{"json": "embebido", "tags": []}',
    ];
    for (var i = 0; i < contenidos.length; i++) {
      almacen.save(Event(
        id: hexDe('bytes-$i'),
        pubkey: autor,
        createdAt: 1700000000 + i,
        kind: 1,
        tags: [
          ['t', 'tema"con\\escapes'],
          ['p', autor],
        ],
        content: contenidos[i],
        sig: hexDe('sig-$i') + hexDe('sig2-$i'),
      ));
    }
    // Gift wrap privado y evento vencido: ninguno se sirve
    // sin AUTH / vencido, tampoco por el camino de bytes.
    final wrapId = hexDe('wrap-bytes');
    almacen.save(Event(
      id: wrapId,
      pubkey: autor,
      createdAt: 1700000100,
      kind: 1059,
      tags: [
        ['p', destinatario]
      ],
      content: 'secreto',
      sig: hexDe('sig-wrap') + hexDe('sig-wrap2'),
    ));
    final vencidoId = hexDe('vencido-bytes');
    almacen.save(Event(
      id: vencidoId,
      pubkey: autor,
      createdAt: 1700000200,
      kind: 1,
      tags: [
        ['expiration', '1700000300']
      ],
      content: 'vencido',
      sig: hexDe('sig-vencido') + hexDe('sig-vencido2'),
    ));

    for (final caso in <List<Map<String, dynamic>>>[
      [
        {
          'kinds': [1]
        }
      ],
      [
        {
          'kinds': [1],
          'limit': 2
        }
      ],
      [
        {
          'kinds': [1],
          'limit': 2
        },
        {
          '#t': ['tema"con\\escapes'],
          'limit': 2
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 0
        }
      ],
      [
        {'limit': 100}
      ],
    ]) {
      final filtros = [for (final f in caso) Filter(f)];
      final eventos = almacen.queryWithMore(filtros);
      final bytes = almacen.queryBytesWithMore(filtros);
      expect(bytes.hasMore, eventos.hasMore, reason: '$caso');
      expect([
        for (final e in bytes.events) e.id
      ], [
        for (final e in eventos.events) e.id
      ], reason: '$caso');
      expect([
        for (final e in bytes.events) jsonDecode(utf8.decode(e.bytes))
      ], [
        for (final e in eventos.events) e.toJson()
      ], reason: '$caso');
      // Sin AUTH el wrap no aparece ni en el amplio sin kinds.
      expect(bytes.events.map((e) => e.id), isNot(contains(wrapId)),
          reason: '$caso');
      expect(bytes.events.map((e) => e.id), isNot(contains(vencidoId)),
          reason: '$caso');
    }

    // Con AUTH del destinatario, el wrap sí se sirve.
    final conAuth = almacen.queryBytesWithMore([
      Filter({
        'kinds': [1059],
        'limit': 10
      })
    ], authenticated: {
      destinatario
    });
    expect([for (final e in conAuth.events) e.id], [wrapId]);
    final sinAuth = almacen.queryBytesWithMore([
      Filter({
        'kinds': [1059],
        'limit': 10
      })
    ]);
    expect(sinAuth.events, isEmpty);

    // liveIds: vivo sí, vencido no, inexistente no; tras
    // borrar la fila, tampoco.
    final vivoId = hexDe('bytes-0');
    expect(almacen.liveIds([vivoId, vencidoId, hexDe('nunca')]), {vivoId});
    almacen.db.execute('DELETE FROM events WHERE id = ?', [vivoId]);
    expect(almacen.liveIds([vivoId]), isEmpty);
    expect(almacen.liveIds(const []), isEmpty);
    almacen.close();
  });
}
