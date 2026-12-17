/// Coherence of the hidden-group cache (hiddenGroups + the
/// SQL gate with its temp table, banco/bench_grupos.py): the
/// result cached per authenticated set and the materialized
/// temp table must follow the real state when the group opens
/// or closes with edit-metadata 9002, and alternating
/// anonymous/member/non-member must not mix the sets.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

void main() {
  test('hidden groups: cache follows private/hidden and membership', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // admin y miembro
    final beto = NostrKeys.generate(); // autenticado no-miembro
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var dt = 0;
    Event ev(NostrKeys quien, int kind, String contenido,
            List<List<String>> tags) =>
        Event.create(quien,
            kind: kind,
            content: contenido,
            tags: tags,
            createdAt: ahora + (dt++));
    const group = 'club-oculto';

    final cAna = await rt.conectar();
    await autenticar(cAna, ana);
    final cBeto = await rt.conectar();
    await autenticar(cBeto, beto);
    final cAnon = await rt.conectar();

    var ok = await publicar(
        cAna,
        ev(ana, 9007, '', [
          ['h', group],
          ['name', 'Club Oculto'],
          ['private'],
          ['hidden'],
        ]));
    expect(ok[2], isTrue, reason: '$ok');
    final chat = ev(ana, 9, 'secreto del club', [
      ['h', group]
    ]);
    ok = await publicar(cAna, chat);
    expect(ok[2], isTrue, reason: '$ok');

    Future<int> cuantos(ClienteWs c, String id) async {
      final r = await pedir(c, id, {
        'kinds': [9],
        '#h': [group]
      });
      return r.eventos.length;
    }

    Future<int> metadata(ClienteWs c, String id) async {
      final r = await pedir(c, id, {
        'kinds': [39000],
        '#d': [group]
      });
      return r.eventos.length;
    }

    Future<int> conteo(ClienteWs c) async {
      c.enviar([
        'COUNT',
        'conteo',
        {
          'kinds': [9],
          '#h': [group]
        }
      ]);
      final m = await c.siguiente();
      expect(m[0], 'COUNT');
      return (m[2] as Map)['count'] as int;
    }

    // Private+hidden: only the authenticated member sees chat
    // and metadata; anonymous and non-member do not, not even
    // when counting. Repeating while alternating exercises the
    // cache and the temp table.
    for (var vuelta = 0; vuelta < 2; vuelta++) {
      expect(await cuantos(cAnon, 'anon$vuelta'), 0);
      expect(await metadata(cAnon, 'anon-meta$vuelta'), 0);
      expect(await conteo(cAnon), 0);
      expect(await cuantos(cBeto, 'beto$vuelta'), 0);
      expect(await cuantos(cAna, 'ana$vuelta'), 1);
      expect(await metadata(cAna, 'ana-meta$vuelta'), 1);
      expect(await conteo(cAna), 1);
    }

    // Open the group (9002 without private/hidden): the cache
    // is invalidated and anonymous now sees chat and metadata.
    ok = await publicar(
        cAna,
        ev(ana, 9002, '', [
          ['h', group],
          ['name', 'Club Oculto'],
        ]));
    expect(ok[2], isTrue, reason: '$ok');
    expect(await cuantos(cAnon, 'anon-abierto'), 1);
    expect(await metadata(cAnon, 'anon-meta-abierto'), 1);
    expect(await conteo(cAnon), 1);

    // Close it again: it hides from anonymous/non-member once
    // more and the member keeps seeing it.
    ok = await publicar(
        cAna,
        ev(ana, 9002, '', [
          ['h', group],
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

  // The temp table updates by difference when alternating sets
  // (banco/bench_grupos_alternados.py): each set must hide
  // exactly its own groups, also when passing through empty
  // and when more than half changes (full reload).
  test('SQL gate alternating hidden sets by difference', () async {
    final dir = await Directory.systemTemp.createTemp('grupos_alt');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(almacen.close);
    String hex(int n) => n.toRadixString(16).padLeft(64, '0');
    for (var i = 0; i < 6; i++) {
      expect(
          almacen.save(Event(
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
          almacen.save(Event(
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
    int visible(Set<String> messages, Set<String> metadata) => almacen.count([
          Filter({
            'kinds': [9, 39000]
          })
        ], ocultarGrupos: messages, ocultarMetadatosGrupos: metadata);
    // Anonymous hides everything; a g0 member hides the rest;
    // alternating does not mix, and repeating a set neither.
    for (var vuelta = 0; vuelta < 2; vuelta++) {
      expect(visible(todos, todos), 0);
      expect(visible(todos.difference({'g0'}), todos.difference({'g0'})), 2);
      expect(visible(todos, todos), 0);
    }
    // Messages only / metadata only, and empty sets.
    expect(visible(todos, const {}), 6);
    expect(visible(const {}, todos), 6);
    expect(visible(const {}, const {}), 12);
    // Large change (full reload) and back to a small difference.
    expect(visible({'g5'}, {'g5'}), 10);
    expect(visible(todos, todos), 0);
    expect(visible(todos.difference({'g5'}), todos.difference({'g5'})), 2);
  });
}
