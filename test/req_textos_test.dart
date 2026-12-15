/// consultarTextosConMas (JSON armado por SQLite para servir REQ)
/// debe dar exactamente los mismos eventos, en el mismo orden y
/// con la misma pista hayMas que consultarConMas (Evento en Dart),
/// incluido contenido con comillas, barras, saltos y unicode que
/// json_object tiene que escapar igual que jsonEncode.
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
  test('textos SQL == eventos Dart, escapes incluidos', () async {
    final dir = await Directory.systemTemp.createTemp('req_textos');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final contenidos = [
      'simple',
      'comillas "dobles" y \'simples\'',
      'barra invertida \\ y \\n literal',
      'salto\nde línea\ty tab',
      'unicode ñandú 🦙 y control ',
      '{"json": "embebido", "tags": []}',
    ];
    for (var i = 0; i < contenidos.length; i++) {
      almacen.guardar(Evento(
        id: hexDe('texto-$i'),
        pubkey: hexDe('autor-textos'),
        createdAt: 1700000000 + i,
        kind: 1,
        tags: [
          ['t', 'tema"con\\escapes'],
          ['p', hexDe('autor-textos')],
        ],
        content: contenidos[i],
        sig: hexDe('sig-$i') + hexDe('sig2-$i'),
      ));
    }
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
          '#t': ['tema"con\\escapes'],
          'limit': 2
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 0
        }
      ],
    ]) {
      final filtros = [for (final f in caso) Filtro(f)];
      final eventos = almacen.consultarConMas(filtros);
      final textos = almacen.consultarTextosConMas(filtros);
      expect(textos.hayMas, eventos.hayMas, reason: '$caso');
      expect([
        for (final t in textos.textos) jsonDecode(t)
      ], [
        for (final e in eventos.eventos) e.aJson()
      ], reason: '$caso');
      // El camino del handler: ids primero, textos por tandas
      // después; mismo orden, misma pista, mismos JSON.
      final porIds = almacen.consultarIdsConMas(filtros);
      expect(porIds.hayMas, eventos.hayMas, reason: '$caso');
      expect(porIds.ids, [for (final e in eventos.eventos) e.id],
          reason: '$caso');
      final tanda = almacen.textosPorIds(porIds.ids);
      expect([
        for (final id in porIds.ids) jsonDecode(tanda[id]!)
      ], [
        for (final e in eventos.eventos) e.aJson()
      ], reason: '$caso');
      // Y en bytes (el camino del handler REQ): exactamente el
      // UTF-8 del texto, escapes y unicode incluidos.
      final tandaBytes = almacen.bytesPorIds(porIds.ids);
      expect(tandaBytes.keys.toSet(), tanda.keys.toSet(), reason: '$caso');
      for (final id in porIds.ids) {
        expect(tandaBytes[id], utf8.encode(tanda[id]!), reason: '$caso $id');
      }
    }
    almacen.cerrar();
  });
}
