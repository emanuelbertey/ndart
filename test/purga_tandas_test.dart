/// Purga NIP-40 por tandas: con muchos vencidos en la base,
/// una consulta purga solo expiredPurgeBatch y lo vencido
/// que queda no se sirve ni se cuenta (el WHERE filtra la
/// expiración), en vez de bloquear el hilo purgando todo
/// (banco/bench_purga_masiva.dart).
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/limits.dart' show expiredPurgeBatch;
import 'package:test/test.dart';

void main() {
  test('vencidos sin purgar no se sirven ni cuentan; purga por tanda',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_purga_tandas');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(almacen.close);
    final db = almacen.db;
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Siembra directa: guardar() rechaza lo ya vencido, y acá
    // hace falta una base con vencidos esperando purga, como
    // queda tras un vencimiento en masa.
    // Cada llamada de abajo purga una tanda: quedan vencidos
    // en la base hasta el final del test.
    const vencidos = expiredPurgeBatch * 6;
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
    final ids = almacen.queryIdsWithMore([
      Filter({
        'kinds': [1],
        'limit': 10
      })
    ]).ids;
    expect(ids, ['f' * 64]);
    expect(enBase(), vencidos + 1 - expiredPurgeBatch);

    // COUNT y cantidad tampoco cuentan vencidos sin purgar.
    expect(
        almacen.count([
          Filter({
            'kinds': [1]
          })
        ]),
        1);
    expect(almacen.totalCount, 1);

    // Registros de negentropy: solo el vivo.
    final registros = almacen.records(
        Filter({
          'kinds': [1]
        }),
        limit: 10);
    expect(registros.map((r) => r.$2), ['f' * 64]);

    // textsByIds no revive un vencido que sigue en la base.
    final vencidoEnBase = db
        .select('SELECT id FROM events WHERE expiration IS NOT NULL LIMIT 1')
        .first['id'] as String;
    expect(almacen.textsByIds([vencidoEnBase, 'f' * 64]).keys, ['f' * 64]);

    // La purga sin límite (apertura) sí vacía todo lo vencido.
    almacen.purgeExpired();
    expect(enBase(), 1);
  });

  test(
      'sin vencimiento cercano la consulta no sondea la purga; '
      'lo guardado por el store vence y se purga igual', () async {
    final dir = await Directory.systemTemp.createTemp('relay_purga_memoria');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(almacen.close);
    final db = almacen.db;
    final autor = NostrKeys.generate();
    int ahora() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
    int enBase() =>
        db.select('SELECT COUNT(*) AS c FROM events').first['c'] as int;
    List<String> ids() => almacen.queryIdsWithMore([
          Filter({
            'kinds': [1],
            'limit': 10
          })
        ]).ids;

    final eterna = Event.create(autor, kind: 1, content: 'eterna');
    expect(almacen.save(eterna), isTrue);
    expect(ids(), [eterna.id]);

    // Un vencido sembrado directo en esta conexión mueve
    // total_changes: la consulta sondea y lo purga, como
    // antes de la memoria.
    db.execute(
        'INSERT INTO events (id, pubkey, created_at, kind, tags, '
        'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
        [
          'd' * 64,
          autor.publicKey,
          ahora() - 100,
          '[["expiration","${ahora() - 10}"]]',
          'vencido directo',
          'ef' * 64,
          ahora() - 10,
        ]);
    expect(ids(), [eterna.id]);
    expect(enBase(), 1, reason: 'total_changes delató la siembra directa');

    // Un vencido que entra por otra conexión no se sirve
    // nunca —el WHERE filtra— y su limpieza física espera
    // a que la memoria se refresque (tope 1 minuto) o a
    // una purga explícita, que siempre sondea.
    final otro = SqliteStore.open('${dir.path}/relay.db');
    otro.db.execute(
        'INSERT INTO events (id, pubkey, created_at, kind, tags, '
        'content, sig, expiration) VALUES (?, ?, ?, 1, ?, ?, ?, ?)',
        [
          'c' * 64,
          autor.publicKey,
          ahora() - 100,
          '[["expiration","${ahora() - 10}"]]',
          'vencido ajeno',
          'ef' * 64,
          ahora() - 10,
        ]);
    otro.close();
    expect(ids(), [eterna.id]);
    expect(enBase(), 2, reason: 'sondeo salteado: nada vencía según memoria');
    expect(almacen.purgeExpired(), 1);
    expect(enBase(), 1);

    // Lo guardado por el store baja la memoria al guardar:
    // al vencer, la primera consulta lo purga de SQLite.
    final vence = ahora() + 1;
    final efimera = Event.create(autor, kind: 1, content: 'efímera', tags: [
      ['expiration', '$vence']
    ]);
    expect(almacen.save(efimera), isTrue);
    expect(ids(), containsAll([eterna.id, efimera.id]));
    final esperaMs =
        (vence + 1) * 1000 - DateTime.now().millisecondsSinceEpoch + 300;
    if (esperaMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: esperaMs));
    }
    expect(ids(), [eterna.id]);
    expect(enBase(), 1, reason: 'vencida purgada por la consulta');
  });
}
