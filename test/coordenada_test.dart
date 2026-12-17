/// Reemplazo direccionable por coordenada autor+kind+d buscando
/// candidatos en event_tags (bench_direccionable.py): sin tag d,
/// d vacío y varios d (manda el primero) se comportan igual que
/// cuando se escaneaban todos los eventos autor+kind.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(String nombre, int creado, List<List<String>> tags,
        {int kind = 30023}) =>
    Event(
      id: hexDe('ev-$nombre'),
      pubkey: hexDe('autor'),
      createdAt: creado,
      kind: kind,
      tags: tags,
      content: nombre,
      sig: hexDe('sig-$nombre') + hexDe('sig2-$nombre'),
    );

void main() {
  test('direccionable: reemplaza solo la misma coordenada', () async {
    final dir = await Directory.systemTemp.createTemp('coordenada');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);

    List<String> ids() => [
          for (final e in almacen.query([
            Filter({
              'kinds': [30023]
            })
          ]))
            e.content,
        ]..sort();

    // d distinto coexiste; mismo d más nuevo reemplaza; más
    // viejo no pisa.
    expect(
        almacen.save(ev('a1', 100, [
          ['d', 'a']
        ])),
        isTrue);
    expect(
        almacen.save(ev('b1', 100, [
          ['d', 'b']
        ])),
        isTrue);
    expect(
        almacen.save(ev('a2', 200, [
          ['d', 'a']
        ])),
        isTrue);
    expect(
        almacen.save(ev('a0', 50, [
          ['d', 'a']
        ])),
        isFalse);
    expect(ids(), ['a2', 'b1']);

    // Sin tag d y con d vacío comparten coordenada ''.
    expect(almacen.save(ev('sin-d', 100, [])), isTrue);
    expect(
        almacen.save(ev('d-vacio', 200, [
          ['d', '']
        ])),
        isTrue);
    expect(ids(), ['a2', 'b1', 'd-vacio']);

    // Varios d: manda el primero; el segundo no es coordenada.
    expect(
        almacen.save(ev('multi', 100, [
          ['d', 'x'],
          ['d', 'y']
        ])),
        isTrue);
    expect(
        almacen.save(ev('solo-y', 200, [
          ['d', 'y']
        ])),
        isTrue);
    expect(ids(), ['a2', 'b1', 'd-vacio', 'multi', 'solo-y']);
    expect(
        almacen.save(ev('x2', 300, [
          ['d', 'x']
        ])),
        isTrue);
    expect(ids(), ['a2', 'b1', 'd-vacio', 'solo-y', 'x2']);

    // Deletion NIP-09 por coordenada: cae solo esa, no el resto.
    final borrado = ev(
        'borra-a',
        400,
        [
          ['a', '30023:${hexDe('autor')}:a']
        ],
        kind: 5);
    expect(almacen.applyDeletion(borrado), isNull);
    expect(ids(), ['b1', 'd-vacio', 'solo-y', 'x2']);
  });
}
