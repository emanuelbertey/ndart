/// Coherencia del cache de grupos ocultos (gruposOcultos +
/// portón SQL con tabla temporal, banco/bench_grupos.py): el
/// resultado cacheado por autenticados y la tabla temporal
/// materializada tienen que seguir al estado real cuando el
/// grupo se abre/cierra con edit-metadata 9002, y alternar
/// anónimo/miembro/no-miembro no puede mezclar conjuntos.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/filtro.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

void main() {
  test('grupos ocultos: cache sigue a private/hidden y membresía', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar(); // admin y miembro
    final beto = ClavesNostr.generar(); // autenticado no-miembro
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var dt = 0;
    Evento ev(ClavesNostr quien, int kind, String contenido,
            List<List<String>> tags) =>
        Evento.crear(quien,
            kind: kind,
            content: contenido,
            tags: tags,
            createdAt: ahora + (dt++));
    const grupo = 'club-oculto';

    final cAna = await rt.conectar();
    await autenticar(cAna, ana);
    final cBeto = await rt.conectar();
    await autenticar(cBeto, beto);
    final cAnon = await rt.conectar();

    var ok = await publicar(
        cAna,
        ev(ana, 9007, '', [
          ['h', grupo],
          ['name', 'Club Oculto'],
          ['private'],
          ['hidden'],
        ]));
    expect(ok[2], isTrue, reason: '$ok');
    final chat = ev(ana, 9, 'secreto del club', [
      ['h', grupo]
    ]);
    ok = await publicar(cAna, chat);
    expect(ok[2], isTrue, reason: '$ok');

    Future<int> cuantos(ClienteWs c, String id) async {
      final r = await pedir(c, id, {
        'kinds': [9],
        '#h': [grupo]
      });
      return r.eventos.length;
    }

    Future<int> metadata(ClienteWs c, String id) async {
      final r = await pedir(c, id, {
        'kinds': [39000],
        '#d': [grupo]
      });
      return r.eventos.length;
    }

    Future<int> conteo(ClienteWs c) async {
      c.enviar([
        'COUNT',
        'conteo',
        {
          'kinds': [9],
          '#h': [grupo]
        }
      ]);
      final m = await c.siguiente();
      expect(m[0], 'COUNT');
      return (m[2] as Map)['count'] as int;
    }

    // Privado+oculto: solo la miembro autenticada ve chat y
    // metadata; anónimo y no-miembro no, ni contando. Repetir
    // alternando ejercita el cache y la tabla temporal.
    for (var vuelta = 0; vuelta < 2; vuelta++) {
      expect(await cuantos(cAnon, 'anon$vuelta'), 0);
      expect(await metadata(cAnon, 'anon-meta$vuelta'), 0);
      expect(await conteo(cAnon), 0);
      expect(await cuantos(cBeto, 'beto$vuelta'), 0);
      expect(await cuantos(cAna, 'ana$vuelta'), 1);
      expect(await metadata(cAna, 'ana-meta$vuelta'), 1);
      expect(await conteo(cAna), 1);
    }

    // Abrir el grupo (9002 sin private/hidden): el cache se
    // invalida y el anónimo pasa a ver chat y metadata.
    ok = await publicar(
        cAna,
        ev(ana, 9002, '', [
          ['h', grupo],
          ['name', 'Club Oculto'],
        ]));
    expect(ok[2], isTrue, reason: '$ok');
    expect(await cuantos(cAnon, 'anon-abierto'), 1);
    expect(await metadata(cAnon, 'anon-meta-abierto'), 1);
    expect(await conteo(cAnon), 1);

    // Re-cerrarlo: vuelve a ocultarse para anónimo/no-miembro y
    // la miembro lo sigue viendo.
    ok = await publicar(
        cAna,
        ev(ana, 9002, '', [
          ['h', grupo],
          ['name', 'Club Oculto'],
          ['private'],
          ['hidden'],
        ]));
    expect(ok[2], isTrue, reason: '$ok');
    expect(await cuantos(cAnon, 'anon-cerrado'), 0);
    expect(await metadata(cAnon, 'anon-meta-cerrado'), 0);
    expect(await cuantos(cBeto, 'beto-cerrado'), 0);
    expect(await cuantos(cAna, 'ana-cerrado'), 1);
  });

  // La tabla temporal se actualiza por diferencia al alternar
  // conjuntos (banco/bench_grupos_alternados.py): cada conjunto
  // tiene que ocultar exactamente lo suyo, también al pasar por
  // vacío y al cambiar más de la mitad (recarga entera).
  test('portón SQL alternando conjuntos ocultos por diferencia', () async {
    final dir = await Directory.systemTemp.createTemp('grupos_alt');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    addTearDown(almacen.cerrar);
    String hex(int n) => n.toRadixString(16).padLeft(64, '0');
    for (var i = 0; i < 6; i++) {
      expect(
          almacen.guardar(Evento(
            id: hex(100 + i),
            pubkey: hex(1),
            createdAt: 1700000000 + i,
            kind: 9,
            tags: [
              ['h', 'g$i']
            ],
            content: 'chat $i',
            sig: hex(2) + hex(3),
          )),
          isTrue);
      expect(
          almacen.guardar(Evento(
            id: hex(200 + i),
            pubkey: hex(1),
            createdAt: 1700000000 + i,
            kind: 39000,
            tags: [
              ['d', 'g$i']
            ],
            content: '',
            sig: hex(2) + hex(3),
          )),
          isTrue);
    }
    final todos = {for (var i = 0; i < 6; i++) 'g$i'};
    int visibles(Set<String> mensajes, Set<String> metadatos) =>
        almacen.contar([
          Filtro({
            'kinds': [9, 39000]
          })
        ], ocultarGrupos: mensajes, ocultarMetadatosGrupos: metadatos);
    // Anónimo oculta todo; miembro de g0 oculta el resto;
    // alternar no mezcla, y repetir el mismo conjunto tampoco.
    for (var vuelta = 0; vuelta < 2; vuelta++) {
      expect(visibles(todos, todos), 0);
      expect(visibles(todos.difference({'g0'}), todos.difference({'g0'})), 2);
      expect(visibles(todos, todos), 0);
    }
    // Solo mensajes / solo metadatos, y conjuntos vacíos.
    expect(visibles(todos, const {}), 6);
    expect(visibles(const {}, todos), 6);
    expect(visibles(const {}, const {}), 12);
    // Cambio grande (recarga entera) y vuelta a diferencia chica.
    expect(visibles({'g5'}, {'g5'}), 10);
    expect(visibles(todos, todos), 0);
    expect(visibles(todos.difference({'g5'}), todos.difference({'g5'})), 2);
  });
}
