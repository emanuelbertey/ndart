/// Duplicado exacto: se compara campo a campo contra la fila
/// guardada y se saltean hash, firma y validadores de forma
/// (ya pasados al entrar). Un id guardado con algún campo
/// adulterado no usa el atajo: el hash no cierra y se rechaza
/// invalid, sin pisar lo guardado.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('isExactDuplicate solo con todos los campos iguales', () async {
    final dir = await Directory.systemTemp.createTemp('relay_dup_exacto');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final claves = NostrKeys.generate();
    final nota = Event.create(claves, kind: 1, content: 'hola', tags: [
      ['t', 'tema'],
      ['p', 'ab' * 32]
    ]);
    expect(almacen.isExactDuplicate(nota), isFalse);
    almacen.save(nota);
    expect(almacen.isExactDuplicate(nota), isTrue);
    Event variante(
            {String? content,
            List<List<String>>? tags,
            String? sig,
            int? kind}) =>
        Event(
            id: nota.id,
            pubkey: nota.pubkey,
            createdAt: nota.createdAt,
            kind: kind ?? nota.kind,
            tags: tags ?? nota.tags,
            content: content ?? nota.content,
            sig: sig ?? nota.sig);
    expect(almacen.isExactDuplicate(variante(content: 'otro')), isFalse);
    expect(
        almacen.isExactDuplicate(variante(tags: [
          ['t', 'otro']
        ])),
        isFalse);
    expect(almacen.isExactDuplicate(variante(sig: '00' * 64)), isFalse);
    expect(almacen.isExactDuplicate(variante(kind: 2)), isFalse);
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('por WS: exacto duplicate, adulterado invalid', () async {
    final r = await levantar();
    addTearDown(r.cerrar);
    final c = await r.conectar();
    final claves = NostrKeys.generate();
    final nota = Event.create(claves, kind: 1, content: 'hola duplicado');
    expect((await publicar(c, nota))[2], isTrue);
    final dup = await publicar(c, nota);
    expect(dup[2], isTrue);
    expect(dup[3], startsWith('duplicate:'));
    // Mismo id y firma, contenido adulterado: no es el evento
    // guardado y el hash no cierra.
    final adulterado = nota.toJson()..['content'] = 'contenido falso';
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
