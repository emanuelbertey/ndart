/// consultar en SQL debe dar exactamente lo mismo que filtrar en
/// Dart con Filtro.coincide: orden, limit por filtro y dedupe.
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

Evento sintetico(int i) => Evento(
      id: hexDe('ev-$i'),
      pubkey: hexDe('autor-${i % 7}'),
      createdAt: 1700000000 + (i % 50), // empates de created_at
      kind: [1, 1, 7, 2][i % 4],
      tags: [
        ['t', 'tema${i % 5}'],
        ['e', hexDe('ev-${i % 13}')],
        ['p', hexDe('autor-${(i + 1) % 7}')],
        ['d', 'doc${i % 3}'],
        ['expiration', '4102444800'],
      ],
      content: 'contenido $i',
      sig: hexDe('sig-$i') + hexDe('sig2-$i'),
    );

List<String> esperado(List<Evento> todos, List<Filtro> filtros) {
  final ordenados = [...todos]..sort((a, b) {
      final c = b.createdAt.compareTo(a.createdAt);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  final vistos = <String>{};
  final salida = <String>[];
  for (final f in filtros) {
    var tomados = 0;
    for (final e in ordenados) {
      if (f.limit != null && tomados >= f.limit!) break;
      if (!f.coincide(e)) continue;
      tomados++;
      if (vistos.add(e.id)) salida.add(e.id);
    }
  }
  final porId = {for (final e in todos) e.id: e};
  salida.sort((a, b) {
    final c = porId[b]!.createdAt.compareTo(porId[a]!.createdAt);
    return c != 0 ? c : a.compareTo(b);
  });
  return salida;
}

void main() {
  test('SQL == Dart en filtros variados', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_sql');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final guardados = <Evento>[];
    for (var i = 0; i < 300; i++) {
      final e = sintetico(i);
      if (almacen.guardar(e)) guardados.add(e);
    }
    final casos = <List<Map<String, dynamic>>>[
      [{}],
      [
        {'kinds': [1], 'limit': 10}
      ],
      [
        {'authors': [hexDe('autor-3').substring(0, 8)]}
      ],
      [
        {'ids': [hexDe('ev-42').substring(0, 6), hexDe('ev-7')]}
      ],
      [
        {'since': 1700000010, 'until': 1700000020, 'kinds': [1, 7]}
      ],
      // Varios kinds: una rama por kind
      // (bench_kinds_valores.py), mismo resultado que Dart.
      [
        {'kinds': [1, 7], 'limit': 10}
      ],
      [
        {'kinds': [1, 7, 2], 'since': 1700000040, 'limit': 7}
      ],
      [
        {'kinds': [7, 1, 1], 'authors': [hexDe('autor-2')], 'limit': 5}
      ],
      [
        {'kinds': [1, 9999], 'limit': 3}
      ],
      [
        {'#t': ['tema2']}
      ],
      // Varios valores de una letra: una rama por valor
      // (bench_tag_valores.py), mismo resultado que Dart.
      [
        {'#t': ['tema1', 'tema3'], 'limit': 10}
      ],
      [
        {'#t': ['tema0', 'tema2', 'tema4'], 'kinds': [1],
         'until': 1700000030, 'limit': 7}
      ],
      [
        {'#t': ['tema1', 'noexiste'], 'authors': [hexDe('autor-2')],
         'limit': 5}
      ],
      [
        {'#e': [hexDe('ev-5')], '#p': [hexDe('autor-1')]}
      ],
      // Varias letras: maneja la más rara y las demás van por
      // PK (bench_tag_letras.py), mismo resultado que Dart.
      [
        {'#t': ['tema1', 'tema2'],
         '#p': [hexDe('autor-1'), hexDe('autor-2')], 'limit': 10}
      ],
      [
        {'#t': ['tema1'], '#d': ['doc1', 'doc2'], 'kinds': [1],
         'until': 1700000030, 'limit': 7}
      ],
      [
        {'#e': [hexDe('ev-5'), hexDe('ev-6')],
         '#p': [hexDe('autor-1')], '#t': ['tema0', 'tema3']}
      ],
      [
        {'#t': ['tema1'], '#p': <String>[]}
      ],
      [
        {'kinds': [1], 'limit': 5},
        {'#t': ['tema1'], 'limit': 5},
      ],
      [
        {'ids': []}
      ],
      [
        {'kinds': [], 'limit': 3}
      ],
      [
        {'#t': []}
      ],
      [
        {'kinds': [1], 'limit': 0}
      ],
      [
        {'authors': ['']}
      ],
    ];
    for (final caso in casos) {
      final filtros = [for (final f in caso) Filtro(f)];
      final obtenido = [for (final e in almacen.consultar(filtros)) e.id];
      expect(obtenido, esperado(guardados, filtros), reason: '$caso');
    }
    almacen.cerrar();

    // Reapertura: migración de tags no duplica ni pierde.
    final reabierto = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final filtros = [Filtro({'#t': ['tema2']})];
    expect([for (final e in reabierto.consultar(filtros)) e.id],
        esperado(guardados, filtros));
    reabierto.cerrar();
  });

  test('migración: base vieja sin event_tags hace backfill', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_mig');
    addTearDown(() => dir.delete(recursive: true));
    final ruta = '${dir.path}/vieja.db';
    final db = sqlite3.open(ruta);
    db.execute('CREATE TABLE events (id TEXT PRIMARY KEY, pubkey TEXT, '
        'created_at INTEGER, kind INTEGER, tags TEXT, content TEXT, '
        'sig TEXT)');
    db.execute('CREATE INDEX idx_events_pubkey ON events(pubkey)');
    for (var i = 0; i < 5; i++) {
      final e = sintetico(i);
      db.execute('INSERT INTO events VALUES (?, ?, ?, ?, ?, ?, ?)', [
        e.id,
        e.pubkey,
        e.createdAt,
        e.kind,
        jsonEncode(e.tags),
        e.content,
        e.sig,
      ]);
    }
    db.close();
    final almacen = AlmacenSqlite.abrir(ruta);
    expect(almacen.consultar([Filtro({'#t': ['tema1']})]).length, 1);
    expect(almacen.consultar([Filtro({'kinds': [1]})]).length, 3);
    almacen.cerrar();
    final reabierto = AlmacenSqlite.abrir(ruta);
    expect(reabierto.consultar([Filtro({'#t': ['tema1']})]).length, 1);
    reabierto.cerrar();
  });

  test('migración: event_tags sin created_at se completa y ordena', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_mig_tag');
    addTearDown(() => dir.delete(recursive: true));
    final ruta = '${dir.path}/vieja.db';
    final db = sqlite3.open(ruta);
    // Esquema anterior a event_tags.created_at, ya en
    // user_version 2 (tags y expiración migrados).
    db.execute('CREATE TABLE events (id TEXT PRIMARY KEY, pubkey TEXT, '
        'created_at INTEGER, kind INTEGER, tags TEXT, content TEXT, '
        'sig TEXT, expiration INTEGER)');
    db.execute('CREATE TABLE event_tags (event_id TEXT NOT NULL, '
        'name TEXT NOT NULL, value TEXT NOT NULL, '
        'PRIMARY KEY (event_id, name, value))');
    db.execute('CREATE INDEX idx_event_tags_name_value '
        'ON event_tags(name, value, event_id)');
    for (var i = 0; i < 5; i++) {
      final e = sintetico(i);
      db.execute('INSERT INTO events VALUES (?, ?, ?, ?, ?, ?, ?, NULL)', [
        e.id,
        e.pubkey,
        e.createdAt,
        e.kind,
        jsonEncode([
          ['t', 'tema']
        ]),
        e.content,
        e.sig,
      ]);
      db.execute(
          'INSERT INTO event_tags VALUES (?, ?, ?)', [e.id, 't', 'tema']);
    }
    db.execute('PRAGMA user_version = 2');
    db.close();
    final almacen = AlmacenSqlite.abrir(ruta);
    // Orden por fecha descendente salido del índice de tags:
    // sintetico(i) tiene created_at creciente con i.
    final ids = [
      for (final e in almacen.consultar([
        Filtro({
          '#t': ['tema'],
          'limit': 3
        })
      ]))
        e.id
    ];
    expect(ids, [sintetico(4).id, sintetico(3).id, sintetico(2).id]);
    almacen.cerrar();
    final check = sqlite3.open(ruta);
    final fechas =
        check.select('SELECT created_at FROM event_tags ORDER BY created_at');
    expect([for (final f in fechas) f['created_at']],
        [for (var i = 0; i < 5; i++) sintetico(i).createdAt]);
    final indices =
        check.select("SELECT name FROM sqlite_master WHERE type = 'index' "
            "AND tbl_name = 'event_tags'");
    expect([for (final f in indices) f['name']],
        contains('idx_event_tags_name_value_created'));
    expect([for (final f in indices) f['name']],
        isNot(contains('idx_event_tags_name_value')));
    check.close();
  });

  test('tag con varios valores: dedupe entre ramas y hayMas', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_tag_valores');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    Evento conTemas(int i, List<String> temas, {int kind = 1}) => Evento(
          id: hexDe('multi-$i'),
          pubkey: hexDe('autor-multi'),
          createdAt: 1700000000 + i,
          kind: kind,
          tags: [
            for (final t in temas) ['t', t],
            if (kind == 1059) ['p', hexDe('destinatario')],
          ],
          content: 'nota $i',
          sig: hexDe('sig-multi-$i') + hexDe('sig2-multi-$i'),
        );
    // El más nuevo trae ambos valores: viene en las dos ramas
    // y tiene que salir una sola vez, sin comerse el limit.
    almacen.guardar(conTemas(5, ['tema', 'otro']));
    almacen.guardar(conTemas(4, ['tema']));
    almacen.guardar(conTemas(3, ['otro']));
    almacen.guardar(conTemas(2, ['tema', 'otro']));
    almacen.guardar(conTemas(1, ['ajeno']));
    final filtro = Filtro({'#t': ['tema', 'otro'], 'limit': 3});
    final r = almacen.consultarIdsConMas([filtro]);
    expect(r.ids, [hexDe('multi-5'), hexDe('multi-4'), hexDe('multi-3')]);
    expect(r.hayMas, isTrue);
    final textos = almacen.consultarTextosConMas([filtro]);
    expect(textos.textos.length, 3);
    expect(textos.hayMas, isTrue);
    // Sin limit que corte: los 4 únicos, hayMas falso.
    final todos = almacen.consultarIdsConMas([
      Filtro({'#t': ['tema', 'otro'], 'limit': 10})
    ]);
    expect(todos.ids.toSet().length, 4);
    expect(todos.hayMas, isFalse);
    // Pista auth: un 1059 con uno de los valores la enciende;
    // con valores ajenos, no.
    expect(almacen.hayOcultosPorAuth([Filtro({'#t': ['tema', 'otro']})]),
        isFalse);
    almacen.guardar(conTemas(6, ['otro'], kind: 1059));
    expect(almacen.hayOcultosPorAuth([Filtro({'#t': ['tema', 'otro']})]),
        isTrue);
    expect(almacen.hayOcultosPorAuth([Filtro({'#t': ['ajeno', 'nada']})]),
        isFalse);
    almacen.cerrar();
  });

  test('varios kinds: ramas, orden entre kinds y hayMas', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_kinds');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    Evento deKind(int i, int kind) => Evento(
          id: hexDe('kinds-$i'),
          pubkey: hexDe('autor-kinds'),
          createdAt: 1700000000 + i,
          kind: kind,
          tags: const [],
          content: 'nota $i',
          sig: hexDe('sig-kinds-$i') + hexDe('sig2-kinds-$i'),
        );
    // Intercalados: el orden final mezcla las ramas por fecha.
    almacen.guardar(deKind(5, 7));
    almacen.guardar(deKind(4, 1));
    almacen.guardar(deKind(3, 30023));
    almacen.guardar(deKind(2, 7));
    almacen.guardar(deKind(1, 1));
    final filtro = Filtro({'kinds': [1, 7], 'limit': 3});
    final r = almacen.consultarIdsConMas([filtro]);
    expect(r.ids, [hexDe('kinds-5'), hexDe('kinds-4'), hexDe('kinds-2')]);
    expect(r.hayMas, isTrue);
    final textos = almacen.consultarTextosConMas([filtro]);
    expect(textos.textos.length, 3);
    expect(textos.hayMas, isTrue);
    // since que deja fuera todo lo pedido: cero, sin hayMas.
    final vacio = almacen.consultarIdsConMas([
      Filtro({'kinds': [1, 7], 'since': 1700000100, 'limit': 3})
    ]);
    expect(vacio.ids, isEmpty);
    expect(vacio.hayMas, isFalse);
    // Sin limit que corte: los 4 de kinds pedidos.
    final todos = almacen.consultarIdsConMas([
      Filtro({'kinds': [1, 7], 'limit': 10})
    ]);
    expect(todos.ids.length, 4);
    expect(todos.hayMas, isFalse);
    almacen.cerrar();
  });

  test('varias letras de tag: conductora rara, dedupe y hayMas', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_tag_letras');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    Evento conTags(int i, List<List<String>> tags, {int kind = 1}) => Evento(
          id: hexDe('letras-$i'),
          pubkey: hexDe('autor-letras'),
          createdAt: 1700000000 + i,
          kind: kind,
          tags: tags,
          content: 'nota $i',
          sig: hexDe('sig-letras-$i') + hexDe('sig2-letras-$i'),
        );
    final ana = hexDe('ana');
    final beto = hexDe('beto');
    // El más nuevo trae dos valores de la letra no conductora:
    // el EXISTS no lo duplica ni se come el limit.
    almacen.guardar(conTags(5, [
      ['t', 'tema'],
      ['p', ana],
      ['p', beto],
    ]));
    almacen.guardar(conTags(4, [
      ['t', 'tema'],
      ['p', beto],
    ]));
    almacen.guardar(conTags(3, [
      ['t', 'otro'],
      ['p', ana],
    ]));
    almacen.guardar(conTags(2, [
      ['t', 'tema'],
      ['p', hexDe('carla')],
    ]));
    almacen.guardar(conTags(1, [
      ['t', 'tema'],
      ['p', ana],
    ]));
    final filtro = Filtro({
      '#t': ['tema', 'otro'],
      '#p': [ana, beto],
      'limit': 3,
    });
    final r = almacen.consultarIdsConMas([filtro]);
    expect(r.ids, [hexDe('letras-5'), hexDe('letras-4'), hexDe('letras-3')]);
    expect(r.hayMas, isTrue);
    final todos = almacen.consultarIdsConMas([
      Filtro({
        '#t': ['tema', 'otro'],
        '#p': [ana, beto],
        'limit': 10,
      })
    ]);
    expect(todos.ids.toSet().length, 4);
    expect(todos.hayMas, isFalse);
    // Pista auth con dos letras: un 1059 que cumple ambas la
    // enciende; si la segunda letra no cumple, no.
    expect(
        almacen.hayOcultosPorAuth([
          Filtro({
            '#t': ['tema'],
            '#p': [ana]
          })
        ]),
        isFalse);
    almacen.guardar(conTags(
        6,
        [
          ['t', 'tema'],
          ['p', ana],
        ],
        kind: 1059));
    expect(
        almacen.hayOcultosPorAuth([
          Filtro({
            '#t': ['tema'],
            '#p': [ana]
          })
        ]),
        isTrue);
    expect(
        almacen.hayOcultosPorAuth([
          Filtro({
            '#t': ['tema'],
            '#p': [hexDe('nadie')]
          })
        ]),
        isFalse);
    almacen.cerrar();
  });

  test('tag común + resto raro: maneja events, dedupe y hayMas', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_tag_resto');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    Evento ev(int i, List<List<String>> tags,
            {int kind = 1, String autor = 'comun'}) =>
        Evento(
          id: hexDe('resto-$i'),
          pubkey: hexDe(autor),
          createdAt: 1700000000 + i,
          kind: kind,
          tags: tags,
          content: 'nota $i',
          sig: hexDe('sig-resto-$i') + hexDe('sig2-resto-$i'),
        );
    // #t tema común (12) contra resto raro: kinds[7] solo 2,
    // autor raro solo 1. El kind 7 más nuevo trae dos valores
    // de la conductora: no se duplica ni se come el limit.
    for (var i = 0; i < 10; i++) {
      almacen.guardar(ev(i, [
        ['t', 'tema']
      ]));
    }
    almacen.guardar(ev(
        10,
        [
          ['t', 'tema'],
          ['t', 'otro'],
        ],
        kind: 7));
    almacen.guardar(ev(
        11,
        [
          ['t', 'tema']
        ],
        kind: 7));
    almacen.guardar(ev(
        12,
        [
          ['t', 'otro']
        ],
        autor: 'raro'));
    final porKind = almacen.consultarIdsConMas([
      Filtro({
        'kinds': [7],
        '#t': ['tema', 'otro'],
        'limit': 1,
      })
    ]);
    expect(porKind.ids, [hexDe('resto-11')]);
    expect(porKind.hayMas, isTrue);
    final porAutor = almacen.consultarIdsConMas([
      Filtro({
        'authors': [hexDe('raro')],
        '#t': ['tema', 'otro'],
        'limit': 10,
      })
    ]);
    expect(porAutor.ids, [hexDe('resto-12')]);
    expect(porAutor.hayMas, isFalse);
    // Resto vacío y privado anónimo: cero, sin caminar el tag.
    expect(
        almacen
            .consultarIdsConMas([
              Filtro({
                'kinds': [6],
                '#t': ['tema'],
                'limit': 10,
              })
            ])
            .ids,
        isEmpty);
    almacen.guardar(ev(
        13,
        [
          ['t', 'tema'],
          ['p', hexDe('destino')],
        ],
        kind: 1059));
    expect(
        almacen
            .consultarIdsConMas([
              Filtro({
                'kinds': [1059],
                '#t': ['tema'],
                'limit': 10,
              })
            ])
            .ids,
        isEmpty);
    // Denso de control: kinds[1] + #t sigue devolviendo lo mismo.
    final denso = almacen.consultarIdsConMas([
      Filtro({
        'kinds': [1],
        '#t': ['tema'],
        'limit': 3,
      })
    ]);
    expect(denso.ids,
        [hexDe('resto-9'), hexDe('resto-8'), hexDe('resto-7')]);
    expect(denso.hayMas, isTrue);
    almacen.cerrar();
  });
}
