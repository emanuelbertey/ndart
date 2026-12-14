/// Borrado NIP-09 por lote (bench_borrado_masivo.dart): un kind 5
/// con cientos de ids se aplica con las mismas reglas que de a
/// uno —propios e inexistentes caen/dejan tumba, el wrap 1059
/// p-tagueado a quien borra cae, y un solo objetivo ajeno
/// rechaza todo sin dejar tumbas ni borrar nada—.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

Evento ev(String nombre,
        {String autor = 'autor',
        int kind = 1,
        int creado = 1700000000,
        List<List<String>> tags = const []}) =>
    Evento(
      id: hexDe('ev-$nombre'),
      pubkey: hexDe(autor),
      createdAt: creado,
      kind: kind,
      tags: tags,
      content: nombre,
      sig: hexDe('sig-$nombre') + hexDe('sig2-$nombre'),
    );

void main() {
  test('kind 5 con 600 ids: propios y wrap caen, ajeno rechaza todo', () async {
    final dir = await Directory.systemTemp.createTemp('borrado_masivo');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);

    final propios = [for (var i = 0; i < 600; i++) ev('propio-$i')];
    for (final e in propios) {
      expect(almacen.guardar(e), isTrue);
    }
    // Gift wrap de una clave descartable, p-tagueado al autor.
    final wrap = ev('wrap', autor: 'descartable', kind: 1059, tags: [
      ['p', hexDe('autor')],
    ]);
    expect(almacen.guardar(wrap), isTrue);
    final ajeno = ev('ajeno', autor: 'otro');
    expect(almacen.guardar(ajeno), isTrue);

    Evento borrado(List<String> ids) =>
        ev('borra-${ids.length}-${ids.first}', kind: 5, tags: [
          for (final id in ids) ['e', id],
        ]);

    // Un ajeno en el lote: no se aplica nada, ni tumbas.
    final conAjeno = borrado([
      for (final e in propios) e.id,
      wrap.id,
      ajeno.id,
      hexDe('inexistente'),
    ]);
    expect(almacen.aplicarBorrado(conAjeno), isNotNull);
    expect(almacen.estaBorrado(propios.first), isFalse);
    expect(almacen.guardar(propios.first), isFalse); // sigue guardado

    // Sin el ajeno: caen propios y wrap, quedan las tumbas.
    final sinAjeno = borrado([
      for (final e in propios) e.id,
      wrap.id,
      hexDe('inexistente'),
      propios.first.id, // duplicado: idempotente
    ]);
    expect(almacen.aplicarBorrado(sinAjeno), isNull);
    expect(almacen.estaBorrado(propios.first), isTrue);
    expect(almacen.guardar(propios.first), isFalse); // tumba
    expect(almacen.guardar(wrap), isFalse); // tumba del destinatario
    final quedan =
        almacen.db.select('SELECT COUNT(*) AS c FROM events').first['c'];
    expect(quedan, 1); // solo el ajeno
  });

  test('wrap 1059 con 1.200 p: la tumba del último bloquea', () async {
    // estaBorrado prueba los p en lotes IN de 500
    // (bench_wrap_borrado.dart): la tumba puede estar en
    // cualquier lote y un p sin tumba no bloquea.
    final dir = await Directory.systemTemp.createTemp('wrap_muchos_p');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);

    Evento wrap(String nombre, String ultimo) =>
        ev(nombre, autor: 'descartable', kind: 1059, tags: [
          for (var i = 0; i < 1199; i++) ['p', hexDe('dest-$i')],
          ['p', hexDe(ultimo)],
        ]);
    final libre = wrap('wrap-libre', 'dest-ultimo');
    expect(almacen.estaBorrado(libre), isFalse);
    expect(almacen.guardar(libre), isTrue);

    final borrado = wrap('wrap-borrado', 'dest-que-borro');
    expect(almacen.guardar(borrado), isTrue);
    final kind5 = ev('borra-wrap', autor: 'dest-que-borro', kind: 5, tags: [
      ['e', borrado.id],
    ]);
    expect(almacen.aplicarBorrado(kind5), isNull);
    expect(almacen.estaBorrado(borrado), isTrue);
    expect(almacen.guardar(borrado), isFalse); // no resucita
    expect(almacen.estaBorrado(libre), isFalse); // otro wrap, sin tumba
  });

  test(
      'kind 5 con coordenadas repetidas y distintas: caen las '
      'pedidas y solo esas', () async {
    // Coordenadas `a` deduplicadas y candidatos por lote
    // (bench_borrado_coords.py): la semántica es la de a una.
    final dir = await Directory.systemTemp.createTemp('borrado_coords');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);
    final autor = hexDe('autor');
    String coord(int kind, String d) => '$kind:$autor:$d';

    final articulo = ev('articulo', kind: 30023, tags: [
      ['d', 'art-1'],
    ]);
    final otroArticulo = ev('otro-articulo', kind: 30023, tags: [
      ['d', 'art-2'],
    ]);
    // Primer `d` manda: este se identifica por 'art-9', no por
    // el segundo 'art-1'.
    final dobleD = ev('doble-d', kind: 30023, tags: [
      ['d', 'art-9'],
      ['d', 'art-1'],
    ]);
    final sinD = ev('sin-d', kind: 30023);
    final perfil = ev('perfil', kind: 0);
    final futuro = ev('futuro', kind: 30023, creado: 1700000100, tags: [
      ['d', 'art-3'],
    ]);
    for (final e in [articulo, otroArticulo, dobleD, sinD, perfil, futuro]) {
      expect(almacen.guardar(e), isTrue, reason: e.content);
    }

    final kind5 = ev('borra-coords', kind: 5, tags: [
      for (var i = 0; i < 600; i++) ['a', coord(30023, 'art-1')],
      ['a', coord(30023, '')], // sinD (y ningún otro)
      ['a', coord(30023, 'art-3')], // futuro: creado después, no cae
      ['a', coord(0, 'lo-que-sea')], // reemplazable: el d no identifica
      ['a', coord(1, 'art-2')], // kind común: no borra por coordenada
    ]);
    expect(almacen.aplicarBorrado(kind5), isNull);
    // Re-aplicar el mismo kind 5 (duplicado) es idempotente.
    expect(almacen.aplicarBorrado(kind5), isNull);

    final quedan = {
      for (final f in almacen.db.select('SELECT id FROM events'))
        f['id'] as String,
    };
    expect(quedan, {otroArticulo.id, dobleD.id, futuro.id});
    // Tumbas: lo borrado por coordenada no resucita con fecha
    // vieja; el de fecha posterior a la tumba sí puede entrar
    // (ya está guardado, así que guardar da duplicado, pero no
    // está borrado).
    expect(almacen.estaBorrado(articulo), isTrue);
    expect(almacen.estaBorrado(sinD), isTrue);
    expect(almacen.estaBorrado(perfil), isTrue);
    expect(almacen.estaBorrado(futuro), isFalse);
    expect(almacen.estaBorrado(otroArticulo), isFalse);
  });
}
