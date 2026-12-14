/// Índice FTS5 de trigramas para `search` NIP-50
/// (almacen_sqlite.dart, _migrarBusqueda): una base vieja sin
/// índice se indexa al abrir, lo borrado sale de la búsqueda
/// (trigger de DELETE), y la semántica sigue siendo subcadena
/// literal: término corto sin trigramas, puntuación y acentos.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/filtro.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

Evento nota(String id, String contenido, {int createdAt = 1700000000}) =>
    Evento(
      id: hexDe(id),
      pubkey: hexDe('autor'),
      createdAt: createdAt,
      kind: 1,
      tags: const [],
      content: contenido,
      sig: hexDe('sig-$id') + hexDe('sig2-$id'),
    );

List<String> buscar(AlmacenSqlite almacen, String search) => [
      for (final e in almacen.consultar([
        Filtro({'search': search})
      ]))
        e.content
    ];

void main() {
  test('base vieja sin FTS se indexa al abrir y busca igual', () async {
    final dir = await Directory.systemTemp.createTemp('busqueda_fts');
    addTearDown(() => dir.delete(recursive: true));
    final ruta = '${dir.path}/vieja.db';
    // Esquema actual pero sin events_fts ni triggers, como una
    // base de antes del índice.
    final db = sqlite3.open(ruta);
    db.execute('CREATE TABLE events (id TEXT PRIMARY KEY, '
        'pubkey TEXT NOT NULL, created_at INTEGER NOT NULL, '
        'kind INTEGER NOT NULL, tags TEXT NOT NULL, '
        'content TEXT NOT NULL, sig TEXT NOT NULL, '
        'expiration INTEGER)');
    for (final e in [
      nota('a', 'el mate amargo'),
      nota('b', 'tereré frío, 100% real'),
      nota('c', 'sin eso'),
    ]) {
      db.execute('INSERT INTO events VALUES (?, ?, ?, ?, ?, ?, ?, NULL)',
          [e.id, e.pubkey, e.createdAt, e.kind, '[]', e.content, e.sig]);
    }
    db.close();

    final almacen = AlmacenSqlite.abrir(ruta);
    expect(buscar(almacen, 'MATE'), ['el mate amargo']);
    expect(buscar(almacen, 'tereré'), ['tereré frío, 100% real']);
    // Puntuación literal y término corto (sin trigramas).
    expect(buscar(almacen, '100%'), ['tereré frío, 100% real']);
    expect(buscar(almacen, 'fr'), ['tereré frío, 100% real']);
    expect(
        almacen.contar([
          Filtro({'search': 'mate'})
        ]),
        1);

    // Lo nuevo entra al índice y lo borrado sale.
    final nueva = nota('d', 'mate nuevo', createdAt: 1700000100);
    expect(almacen.guardar(nueva), isTrue);
    expect(buscar(almacen, 'mate'), contains('mate nuevo'));
    almacen.aplicarBorrado(Evento(
      id: hexDe('borrado'),
      pubkey: nueva.pubkey,
      createdAt: 1700000200,
      kind: 5,
      tags: [
        ['e', nueva.id]
      ],
      content: '',
      sig: hexDe('sig-b') + hexDe('sig2-b'),
    ));
    expect(buscar(almacen, 'mate'), ['el mate amargo']);
    almacen.cerrar();

    // Reapertura: el índice ya existe, no se reconstruye ni se
    // pierde nada.
    final reabierto = AlmacenSqlite.abrir(ruta);
    expect(buscar(reabierto, 'mate'), ['el mate amargo']);
    reabierto.cerrar();
  });

  test('ventana reciente: común acota, raro viejo va a la exacta', () async {
    final dir = await Directory.systemTemp.createTemp('busqueda_ventana');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    // El más relevante de todos queda fuera de la ventana de
    // 1.000 (limit chico): rankear las 2.100 coincidencias es
    // el costo que la ventana acota (bench_busqueda.py).
    expect(
        almacen.guardar(nota('viejo', 'comun comun comun comun quirquincho',
            createdAt: 1700000000)),
        isTrue);
    for (var i = 0; i < 2099; i++) {
      almacen.guardar(nota('n$i', 'nota comun $i', createdAt: 1700000001 + i));
    }
    final r = almacen.consultarConMas([
      Filtro({'search': 'comun', 'limit': 10})
    ]);
    expect(r.eventos.length, 10);
    expect(r.hayMas, isTrue);
    expect(r.eventos.map((e) => e.content),
        isNot(contains('comun comun comun comun quirquincho')));
    // Término corto común: mismo camino de ventana.
    final corto = almacen.consultarConMas([
      Filtro({'search': 'co', 'limit': 10})
    ]);
    expect(corto.eventos.length, 10);
    expect(corto.hayMas, isTrue);
    // Raro y viejo: la ventana no alcanza y la exacta FTS lo
    // encuentra igual, sin perderlo por la ventana.
    expect(buscar(almacen, 'quirquincho'),
        ['comun comun comun comun quirquincho']);
    almacen.cerrar();
  });
}
