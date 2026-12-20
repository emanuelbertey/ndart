/// Reapertura de una base ya migrada (sqlite_schema.dart): el
/// backfill de `expiration` NIP-40 es migración única
/// (`user_version` 2) y no un escaneo de `events` en cada
/// arranque (banco/bench_apertura.dart). Una base vieja sin la
/// columna igual se backfillea, se purga lo vencido y se
/// indexan los tags (migración 1, que corre antes).
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/filter.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('base vieja sin expiration: backfill, purga y tags al abrir', () async {
    final dir = await Directory.systemTemp.createTemp('apertura');
    addTearDown(() => dir.delete(recursive: true));
    final ruta = '${dir.path}/vieja.db';
    // Esquema de antes de la columna expiration y de
    // event_tags, user_version 0.
    final db = sqlite3.open(ruta);
    db.execute('CREATE TABLE events (id TEXT PRIMARY KEY, '
        'pubkey TEXT NOT NULL, created_at INTEGER NOT NULL, '
        'kind INTEGER NOT NULL, tags TEXT NOT NULL, '
        'content TEXT NOT NULL, sig TEXT NOT NULL)');
    void fila(String id, String tags, String contenido) {
      db.execute('INSERT INTO events VALUES (?, ?, 1700000000, 1, ?, ?, ?)', [
        hexDe(id),
        hexDe('autor'),
        tags,
        contenido,
        hexDe('sig-$id') + hexDe('sig2-$id'),
      ]);
    }

    fila('vencida', '[["expiration","1700000100"]]', 'vencida');
    fila('futura', '[["expiration","4102444800"],["t","nostr"]]', 'futura');
    fila('comun', '[["t","nostr"]]', 'comun');
    db.close();

    final almacen = SqliteStore.open(ruta);
    // La vencida se backfilleó y se purgó; quedan las otras dos.
    expect(almacen.totalCount, 2);
    final contenidos = [
      for (final e in almacen.query([
        Filter({
          '#t': ['nostr']
        })
      ]))
        e.content
    ];
    expect(contenidos, containsAll(['futura', 'comun']));
    // La futura trae la columna poblada desde el tag.
    final exp = almacen.db.select(
        'SELECT expiration FROM events WHERE id = ?', [hexDe('futura')]);
    expect(exp.first['expiration'], 4102444800);
    final version = almacen.db.select('PRAGMA user_version').first.values.first;
    // 1 tags, 2 expiración, 3 event_tags.created_at,
    // 4 índices con expiration. La 5 (columna raw) solo
    // sube con [database] raw = true; el default es false.
    expect(version, 4);
    almacen.close();

    // Reapertura: no se re-backfillea. Una fila que entra por
    // guardar ya trae la columna; si algo la deja en NULL por
    // fuera, el arranque no vuelve a escanear la tabla.
    final cruda = sqlite3.open(ruta);
    cruda.execute(
        'UPDATE events SET expiration = NULL WHERE id = ?', [hexDe('futura')]);
    cruda.close();
    final reabierto = SqliteStore.open(ruta);
    final exp2 = reabierto.db.select(
        'SELECT expiration FROM events WHERE id = ?', [hexDe('futura')]);
    expect(exp2.first['expiration'], isNull);
    expect(reabierto.totalCount, 2);
    reabierto.close();
  });
}
