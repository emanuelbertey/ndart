/// Columna raw (JSON pre-serializado al insertar): los bytes
/// servidos son los mismos que armaba la concatenación SQL,
/// una fila con raw NULL (binario viejo) se sirve igual por
/// el fallback, y al reabrir una base anterior a la columna
/// (user_version 4) el backfill la llena sin cambiar bytes.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('raw == fallback == backfill, byte a byte', () async {
    final dir = await Directory.systemTemp.createTemp('raw_column');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    var almacen = SqliteStore.open(path, const RelayConfig(databaseRaw: true));
    final autor = hexDe('autor-raw');
    final eventos = <Event>[
      for (var i = 0; i < 5; i++)
        Event(
          id: hexDe('raw-$i'),
          pubkey: autor,
          createdAt: 1700000000 + i,
          kind: 1,
          tags: [
            ['t', 'tema"con\\escapes\u0001'],
            ['p', autor],
          ],
          content: 'contenido $i ñandú 🦙 "comillas" \\ \n \u0001',
          sig: hexDe('sig-raw-$i') + hexDe('sig2-raw-$i'),
        ),
    ];
    for (final e in eventos) {
      expect(almacen.save(e), isTrue);
    }
    final filtro = [
      Filter({
        'kinds': [1],
        'limit': 100
      })
    ];
    List<List<int>> bytes() =>
        [for (final e in almacen.queryBytesWithMore(filtro).events) e.bytes];
    final conRaw = bytes();
    expect(conRaw.length, eventos.length);
    // Parseado == el evento guardado.
    for (final b in conRaw) {
      final parsed = jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
      final original = eventos.singleWhere((e) => e.id == parsed['id']);
      expect(parsed, original.toJson());
    }
    // textos y tandas dan lo mismo que la consulta única.
    expect(almacen.queryTextsWithMore(filtro).texts,
        [for (final b in conRaw) utf8.decode(b)]);
    final ids = almacen.queryIdsWithMore(filtro).ids;
    expect([
      for (final id in ids) almacen.bytesByIds([id])[id]
    ], conRaw);
    // Fallback: raw NULL se arma por concatenación, mismos bytes.
    almacen.prepared.executePrepared('UPDATE events SET raw = NULL', []);
    expect(bytes(), conRaw);
    // Backfill: base "vieja" (user_version 4) al reabrir.
    almacen.prepared.executePrepared('PRAGMA user_version = 4', []);
    almacen.close();
    almacen = SqliteStore.open(path, const RelayConfig(databaseRaw: true));
    addTearDown(almacen.close);
    final nulos = almacen.prepared.selectPrepared(
        'SELECT count(*) AS c FROM events WHERE raw IS NULL', []).first['c'];
    expect(nulos, 0);
    expect(bytes(), conRaw);
  });

  test('raw=false (default): no fill, same bytes; toggle clears/refills',
      () async {
    final dir = await Directory.systemTemp.createTemp('raw_off');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    final autor = hexDe('autor-raw-off');
    final eventos = <Event>[
      for (var i = 0; i < 3; i++)
        Event(
          id: hexDe('raw-off-$i'),
          pubkey: autor,
          createdAt: 1700000000 + i,
          kind: 1,
          tags: [
            ['t', 'tema']
          ],
          content: 'contenido $i ñandú',
          sig: hexDe('sig-off-$i') + hexDe('sig2-off-$i'),
        ),
    ];
    final filtro = [
      Filter({
        'kinds': [1],
        'limit': 100
      })
    ];
    int rawCount(SqliteStore a, String cond) => a.prepared.selectPrepared(
        'SELECT count(*) AS c FROM events WHERE raw IS $cond',
        []).first['c'] as int;

    // Default: inserts leave raw NULL, bytes assembled.
    var almacen = SqliteStore.open(path);
    for (final e in eventos) {
      expect(almacen.save(e), isTrue);
    }
    expect(rawCount(almacen, 'NOT NULL'), 0);
    final sinRaw = [
      for (final e in almacen.queryBytesWithMore(filtro).events) e.bytes
    ];
    expect(sinRaw.length, eventos.length);
    almacen.close();

    // raw=true on reopen backfills; same bytes.
    almacen = SqliteStore.open(path, const RelayConfig(databaseRaw: true));
    expect(rawCount(almacen, 'NULL'), 0);
    expect([for (final e in almacen.queryBytesWithMore(filtro).events) e.bytes],
        sinRaw);
    almacen.close();

    // Back to the default: column cleared, same bytes.
    almacen = SqliteStore.open(path);
    addTearDown(almacen.close);
    expect(rawCount(almacen, 'NOT NULL'), 0);
    expect([for (final e in almacen.queryBytesWithMore(filtro).events) e.bytes],
        sinRaw);
  });

  test('TOML [database] raw: default false, true, alias, invalid', () async {
    final dir = await Directory.systemTemp.createTemp('raw_toml');
    addTearDown(() => dir.delete(recursive: true));
    (RelayConfig, List<String>) load(String toml) {
      final f = File('${dir.path}/relay.toml')..writeAsStringSync(toml);
      return RelayConfig.load(path: f.path, environment: const {});
    }

    expect(load('[database]\n').$1.databaseRaw, isFalse);
    expect(load('[database]\nraw = false\n').$1.databaseRaw, isFalse);
    expect(load('[database]\nraw = true\n').$1.databaseRaw, isTrue);
    expect(load('[base_de_datos]\ncrudo = true\n').$1.databaseRaw, isTrue);
    final (bad, warnings) = load('[database]\nraw = "si"\n');
    expect(bad.databaseRaw, isFalse);
    expect(warnings.join(' '), contains('raw'));
  });
}
