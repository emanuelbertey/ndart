/// Duplicado exacto: se compara campo a campo contra la fila
/// guardada y se saltean hash, firma y validadores de forma
/// (ya pasados al entrar). Un id guardado con algún campo
/// adulterado no usa el atajo: el hash no cierra y se rechaza
/// invalid, sin pisar lo guardado.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('esDuplicadoExacto solo con todos los campos iguales', () async {
    final dir = await Directory.systemTemp.createTemp('relay_dup_exacto');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final claves = ClavesNostr.generar();
    final nota = Evento.crear(claves, kind: 1, content: 'hola', tags: [
      ['t', 'tema'],
      ['p', 'ab' * 32]
    ]);
    expect(almacen.esDuplicadoExacto(nota), isFalse);
    almacen.guardar(nota);
    expect(almacen.esDuplicadoExacto(nota), isTrue);
    Evento variante(
            {String? content,
            List<List<String>>? tags,
            String? sig,
            int? kind}) =>
        Evento(
            id: nota.id,
            pubkey: nota.pubkey,
            createdAt: nota.createdAt,
            kind: kind ?? nota.kind,
            tags: tags ?? nota.tags,
            content: content ?? nota.content,
            sig: sig ?? nota.sig);
    expect(almacen.esDuplicadoExacto(variante(content: 'otro')), isFalse);
    expect(
        almacen.esDuplicadoExacto(variante(tags: [
          ['t', 'otro']
        ])),
        isFalse);
    expect(almacen.esDuplicadoExacto(variante(sig: '00' * 64)), isFalse);
    expect(almacen.esDuplicadoExacto(variante(kind: 2)), isFalse);
    almacen.cerrar();
    await dir.delete(recursive: true);
  });

  test('por WS: exacto duplicate, adulterado invalid', () async {
    final r = await levantar();
    addTearDown(r.cerrar);
    final c = await r.conectar();
    final claves = ClavesNostr.generar();
    final nota = Evento.crear(claves, kind: 1, content: 'hola duplicado');
    expect((await publicar(c, nota))[2], isTrue);
    final dup = await publicar(c, nota);
    expect(dup[2], isTrue);
    expect(dup[3], startsWith('duplicate:'));
    // Mismo id y firma, contenido adulterado: no es el evento
    // guardado y el hash no cierra.
    final adulterado = nota.aJson()..['content'] = 'contenido falso';
    c.enviar(['EVENT', adulterado]);
    var m = await c.siguiente();
    if (m[0] == 'AUTH') m = await c.siguiente();
    expect(m[0], 'OK');
    expect(m[2], isFalse);
    expect(m[3], startsWith('invalid:'));
    // Lo guardado sigue siendo el original.
    final pedido = await pedir(c, 's1', {
      'ids': [nota.id]
    });
    expect(pedido.eventos.single['content'], 'hola duplicado');
  });
}
