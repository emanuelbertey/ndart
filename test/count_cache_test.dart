/// Cache de conteos exactos (contar en almacen_sqlite.dart):
/// repetir el mismo COUNT sin escrituras no re-escanea, pero
/// cualquier escritura —guardar, borrado NIP-09, vanish NIP-62,
/// purga NIP-40, DELETE directo tipo RPC NIP-86/grupo NIP-29 u
/// otra conexión sobre la misma base— se refleja en el conteo
/// siguiente. Autenticados y grupos ocultos son claves distintas.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/filtro.dart';
import 'package:test/test.dart';

void main() {
  test('conteo cacheado se invalida con cada escritura', () async {
    final dir = await Directory.systemTemp.createTemp('relay_count_cache');
    final ruta = '${dir.path}/relay.db';
    final almacen = AlmacenSqlite.abrir(ruta);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var ts = ahora - 1000;
    Evento nota(ClavesNostr c, String texto,
            {int kind = 1, List<List<String>> tags = const []}) =>
        Evento.crear(c,
            kind: kind, content: texto, tags: tags, createdAt: ts++);
    int contarKind1() => almacen.contar([
          Filtro({
            'kinds': [1]
          })
        ]);

    final n1 = nota(ana, 'uno');
    final n2 = nota(ana, 'dos');
    almacen.guardar(n1);
    almacen.guardar(n2);
    expect(contarKind1(), 2);
    expect(contarKind1(), 2); // repetido: cache

    // Duplicado: no escribe, el conteo sigue.
    expect(almacen.guardar(n1), isFalse);
    expect(contarKind1(), 2);

    // Guardar nuevo invalida.
    final n3 = nota(beto, 'tres');
    almacen.guardar(n3);
    expect(contarKind1(), 3);
    expect(contarKind1(), 3);

    // Borrado NIP-09 invalida.
    final borrado = nota(ana, '', kind: 5, tags: [
      ['e', n1.id]
    ]);
    expect(almacen.aplicarBorrado(borrado), isNull);
    expect(contarKind1(), 2);

    // DELETE directo sobre la misma conexión (RPC NIP-86,
    // moderación NIP-29) invalida igual.
    almacen.db.execute('DELETE FROM events WHERE id = ?', [n2.id]);
    expect(contarKind1(), 1);

    // Otra conexión sobre la misma base (data_version).
    final otro = AlmacenSqlite.abrir(ruta);
    otro.guardar(nota(beto, 'desde otra conexión'));
    expect(contarKind1(), 2);
    otro.cerrar();

    // Purga NIP-40: expira y el conteo baja sin guardar nada.
    almacen.guardar(nota(ana, 'efímera', tags: [
      ['expiration', '${ahora + 60}']
    ]));
    expect(contarKind1(), 3);
    expect(almacen.purgarExpirados(ahora + 61), 1);
    expect(contarKind1(), 2);

    // Vanish NIP-62 invalida.
    expect(almacen.aplicarVanish(beto.publica, ahora), greaterThan(0));
    expect(contarKind1(), 0);

    almacen.cerrar();
    await dir.delete(recursive: true);
  });

  test('autenticados y grupos ocultos no comparten conteo', () async {
    final dir = await Directory.systemTemp.createTemp('relay_count_cache2');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final ana = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Dato de app kind 78: solo lo cuenta su dueño autenticado.
    almacen.guardar(
        Evento.crear(ana, kind: 78, content: 'privado', createdAt: ahora - 10));
    // Mensaje de grupo privado: h=grupo1 oculto a anónimos.
    almacen.guardar(Evento.crear(ana,
        kind: 9,
        content: 'en grupo',
        tags: [
          ['h', 'grupo1']
        ],
        createdAt: ahora - 9));
    final todo = [Filtro({})];
    expect(almacen.contar(todo), 1); // solo el de grupo, sin ocultar
    expect(almacen.contar(todo, autenticados: {ana.publica}), 2);
    expect(almacen.contar(todo), 1); // el cache no mezcla claves
    expect(almacen.contar(todo, ocultarGrupos: {'grupo1'}), 0);
    expect(
        almacen.contar(todo,
            autenticados: {ana.publica}, ocultarGrupos: {'grupo1'}),
        1);
    expect(almacen.contar(todo), 1);
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
