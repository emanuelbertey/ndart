/// Purga NIP-40 por tandas: con muchos vencidos en la base,
/// una consulta purga solo tandaPurgaExpirados y lo vencido
/// que queda no se sirve ni se cuenta (el WHERE filtra la
/// expiración), en vez de bloquear el hilo purgando todo
/// (banco/bench_purga_masiva.dart).
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/filtro.dart';
import 'package:ndart/limites.dart' show tandaPurgaExpirados;
import 'package:test/test.dart';

void main() {
  test('vencidos sin purgar no se sirven ni cuentan; purga por tanda',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_purga_tandas');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);
    final db = almacen.db;
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Siembra directa: guardar() rechaza lo ya vencido, y acá
    // hace falta una base con vencidos esperando purga, como
    // queda tras un vencimiento en masa.
    // Cada llamada de abajo purga una tanda: quedan vencidos
    // en la base hasta el final del test.
    const vencidos = tandaPurgaExpirados * 6;
    db.execute('BEGIN');
    final ins = db.prepare('INSERT INTO events '
        '(id, pubkey, created_at, kind, tags, content, sig, expiration) '
        'VALUES (?, ?, ?, 1, ?, ?, ?, ?)');
    for (var i = 0; i < vencidos; i++) {
      ins.execute([
        i.toRadixString(16).padLeft(64, '0'),
        'ab' * 32,
        ahora - 1000 + i,
        '[["expiration","${ahora - 10}"]]',
        'vencido $i',
        'ef' * 64,
        ahora - 10,
      ]);
    }
    ins.execute([
      'f' * 64,
      'ab' * 32,
      ahora,
      '[]',
      'vivo',
      'ef' * 64,
      null,
    ]);
    ins.close();
    db.execute('COMMIT');

    int enBase() =>
        db.select('SELECT COUNT(*) AS c FROM events').first['c'] as int;
    expect(enBase(), vencidos + 1);

    // La consulta sirve solo el vivo y purga una tanda.
    final ids = almacen.consultarIdsConMas([
      Filtro({
        'kinds': [1],
        'limit': 10
      })
    ]).ids;
    expect(ids, ['f' * 64]);
    expect(enBase(), vencidos + 1 - tandaPurgaExpirados);

    // COUNT y cantidad tampoco cuentan vencidos sin purgar.
    expect(
        almacen.contar([
          Filtro({
            'kinds': [1]
          })
        ]),
        1);
    expect(almacen.cantidad, 1);

    // Registros de negentropy: solo el vivo.
    final registros = almacen.registros(
        Filtro({
          'kinds': [1]
        }),
        limite: 10);
    expect(registros.map((r) => r.$2), ['f' * 64]);

    // textosPorIds no revive un vencido que sigue en la base.
    final vencidoEnBase = db
        .select('SELECT id FROM events WHERE expiration IS NOT NULL LIMIT 1')
        .first['id'] as String;
    expect(almacen.textosPorIds([vencidoEnBase, 'f' * 64]).keys, ['f' * 64]);

    // La purga sin límite (apertura) sí vacía todo lo vencido.
    almacen.purgarExpirados();
    expect(enBase(), 1);
  });
}
