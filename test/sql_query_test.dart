/// Querying in SQL must give exactly the same as filtering
/// in Dart with Filter.coincide: order, per-filter limit
/// and deduplication.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

String hexDe(String s) => sha256.convert(utf8.encode(s)).toString();

Event sintetico(int i) => Event(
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

List<String> esperado(List<Event> todos, List<Filter> filtros) {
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
      if (!f.matches(e)) continue;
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
    final dir = await Directory.systemTemp.createTemp('sql_query');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final guardados = <Event>[];
    for (var i = 0; i < 300; i++) {
      final e = sintetico(i);
      if (almacen.save(e)) guardados.add(e);
    }
    final casos = <List<Map<String, dynamic>>>[
      [{}],
      [
        {
          'kinds': [1],
          'limit': 10
        }
      ],
      [
        {
          'authors': [hexDe('autor-3').substring(0, 8)]
        }
      ],
      [
        {
          'ids': [hexDe('ev-42').substring(0, 6), hexDe('ev-7')]
        }
      ],
      [
        {
          'since': 1700000010,
          'until': 1700000020,
          'kinds': [1, 7]
        }
      ],
      // Several kinds: one branch per kind
      // (bench_kinds_valores.py), same result as Dart.
      [
        {
          'kinds': [1, 7],
          'limit': 10
        }
      ],
      [
        {
          'kinds': [1, 7, 2],
          'since': 1700000040,
          'limit': 7
        }
      ],
      [
        {
          'kinds': [7, 1, 1],
          'authors': [hexDe('autor-2')],
          'limit': 5
        }
      ],
      [
        {
          'kinds': [1, 9999],
          'limit': 3
        }
      ],
      [
        {
          '#t': ['tema2']
        }
      ],
      // Several values of one letter: one branch per value
      // (bench_tag_valores.py), same result as Dart.
      [
        {
          '#t': ['tema1', 'tema3'],
          'limit': 10
        }
      ],
      [
        {
          '#t': ['tema0', 'tema2', 'tema4'],
          'kinds': [1],
          'until': 1700000030,
          'limit': 7
        }
      ],
      [
        {
          '#t': ['tema1', 'noexiste'],
          'authors': [hexDe('autor-2')],
          'limit': 5
        }
      ],
      [
        {
          '#e': [hexDe('ev-5')],
          '#p': [hexDe('autor-1')]
        }
      ],
      // Several letters: the rarest drives and the others go
      // by primary key (bench_tag_letras.py), same result
      // as Dart.
      [
        {
          '#t': ['tema1', 'tema2'],
          '#p': [hexDe('autor-1'), hexDe('autor-2')],
          'limit': 10
        }
      ],
      [
        {
          '#t': ['tema1'],
          '#d': ['doc1', 'doc2'],
          'kinds': [1],
          'until': 1700000030,
          'limit': 7
        }
      ],
      [
        {
          '#e': [hexDe('ev-5'), hexDe('ev-6')],
          '#p': [hexDe('autor-1')],
          '#t': ['tema0', 'tema3']
        }
      ],
      [
        {
          '#t': ['tema1'],
          '#p': <String>[]
        }
      ],
      [
        {
          'kinds': [1],
          'limit': 5
        },
        {
          '#t': ['tema1'],
          'limit': 5
        },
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
        {
          'kinds': [1],
          'limit': 0
        }
      ],
      [
        {
          'authors': ['']
        }
      ],
    ];
    for (final caso in casos) {
      final filtros = [for (final f in caso) Filter(f)];
      final obtenido = [for (final e in almacen.query(filtros)) e.id];
      expect(obtenido, esperado(guardados, filtros), reason: '$caso');
    }
    almacen.close();

    // Reopening: the tag migration neither duplicates nor loses.
    final reabierto = SqliteStore.open('${dir.path}/relay.db');
    final filtros = [
      Filter({
        '#t': ['tema2']
      })
    ];
    expect([for (final e in reabierto.query(filtros)) e.id],
        esperado(guardados, filtros));
    reabierto.close();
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
    final almacen = SqliteStore.open(ruta);
    expect(
        almacen.query([
          Filter({
            '#t': ['tema1']
          })
        ]).length,
        1);
    expect(
        almacen.query([
          Filter({
            'kinds': [1]
          })
        ]).length,
        3);
    almacen.close();
    final reabierto = SqliteStore.open(ruta);
    expect(
        reabierto.query([
          Filter({
            '#t': ['tema1']
          })
        ]).length,
        1);
    reabierto.close();
  });

  test('migración: event_tags sin created_at se completa y ordena', () async {
    final dir = await Directory.systemTemp.createTemp('sql_query_mig_tag');
    addTearDown(() => dir.delete(recursive: true));
    final ruta = '${dir.path}/vieja.db';
    final db = sqlite3.open(ruta);
    // Schema from before event_tags.created_at, already at
    // user_version 2 (tags and expiration migrated).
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
    final almacen = SqliteStore.open(ruta);
    // Descending date order coming from the tag index:
    // sintetico(i) has created_at increasing with i.
    final ids = [
      for (final e in almacen.query([
        Filter({
          '#t': ['tema'],
          'limit': 3
        })
      ]))
        e.id
    ];
    expect(ids, [sintetico(4).id, sintetico(3).id, sintetico(2).id]);
    almacen.close();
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
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    Event conTemas(int i, List<String> temas, {int kind = 1}) => Event(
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
    // The newest carries both values: it comes in both
    // branches and must come out only once, without eating
    // the limit.
    almacen.save(conTemas(5, ['tema', 'otro']));
    almacen.save(conTemas(4, ['tema']));
    almacen.save(conTemas(3, ['otro']));
    almacen.save(conTemas(2, ['tema', 'otro']));
    almacen.save(conTemas(1, ['ajeno']));
    final filtro = Filter({
      '#t': ['tema', 'otro'],
      'limit': 3
    });
    final r = almacen.queryIdsWithMore([filtro]);
    expect(r.ids, [hexDe('multi-5'), hexDe('multi-4'), hexDe('multi-3')]);
    expect(r.hasMore, isTrue);
    final textos = almacen.queryTextsWithMore([filtro]);
    expect(textos.texts.length, 3);
    expect(textos.hasMore, isTrue);
    // Without a cutting limit: the 4 unique ones, hasMore false.
    final todos = almacen.queryIdsWithMore([
      Filter({
        '#t': ['tema', 'otro'],
        'limit': 10
      })
    ]);
    expect(todos.ids.toSet().length, 4);
    expect(todos.hasMore, isFalse);
    // Auth hint: a 1059 with one of the values turns it on;
    // with unrelated values, it does not.
    expect(
        almacen.hasAuthHidden([
          Filter({
            '#t': ['tema', 'otro']
          })
        ]),
        isFalse);
    almacen.save(conTemas(6, ['otro'], kind: 1059));
    expect(
        almacen.hasAuthHidden([
          Filter({
            '#t': ['tema', 'otro']
          })
        ]),
        isTrue);
    expect(
        almacen.hasAuthHidden([
          Filter({
            '#t': ['ajeno', 'nada']
          })
        ]),
        isFalse);
    almacen.close();
  });

  test('varios kinds: ramas, orden entre kinds y hayMas', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_kinds');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    Event deKind(int i, int kind) => Event(
          id: hexDe('kinds-$i'),
          pubkey: hexDe('autor-kinds'),
          createdAt: 1700000000 + i,
          kind: kind,
          tags: const [],
          content: 'nota $i',
          sig: hexDe('sig-kinds-$i') + hexDe('sig2-kinds-$i'),
        );
    // Interleaved: the final order mixes the branches by date.
    almacen.save(deKind(5, 7));
    almacen.save(deKind(4, 1));
    almacen.save(deKind(3, 30023));
    almacen.save(deKind(2, 7));
    almacen.save(deKind(1, 1));
    final filtro = Filter({
      'kinds': [1, 7],
      'limit': 3
    });
    final r = almacen.queryIdsWithMore([filtro]);
    expect(r.ids, [hexDe('kinds-5'), hexDe('kinds-4'), hexDe('kinds-2')]);
    expect(r.hasMore, isTrue);
    final textos = almacen.queryTextsWithMore([filtro]);
    expect(textos.texts.length, 3);
    expect(textos.hasMore, isTrue);
    // A since that leaves out everything asked: zero, no hasMore.
    final vacio = almacen.queryIdsWithMore([
      Filter({
        'kinds': [1, 7],
        'since': 1700000100,
        'limit': 3
      })
    ]);
    expect(vacio.ids, isEmpty);
    expect(vacio.hasMore, isFalse);
    // Without a cutting limit: the 4 of the requested kinds.
    final todos = almacen.queryIdsWithMore([
      Filter({
        'kinds': [1, 7],
        'limit': 10
      })
    ]);
    expect(todos.ids.length, 4);
    expect(todos.hasMore, isFalse);
    almacen.close();
  });

  test('varias letras de tag: conductora rara, dedupe y hayMas', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_tag_letras');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    Event conTags(int i, List<List<String>> tags, {int kind = 1}) => Event(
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
    // The newest carries two values of the non-driving
    // letter: the EXISTS does not duplicate it or eat the
    // limit.
    almacen.save(conTags(5, [
      ['t', 'tema'],
      ['p', ana],
      ['p', beto],
    ]));
    almacen.save(conTags(4, [
      ['t', 'tema'],
      ['p', beto],
    ]));
    almacen.save(conTags(3, [
      ['t', 'otro'],
      ['p', ana],
    ]));
    almacen.save(conTags(2, [
      ['t', 'tema'],
      ['p', hexDe('carla')],
    ]));
    almacen.save(conTags(1, [
      ['t', 'tema'],
      ['p', ana],
    ]));
    final filtro = Filter({
      '#t': ['tema', 'otro'],
      '#p': [ana, beto],
      'limit': 3,
    });
    final r = almacen.queryIdsWithMore([filtro]);
    expect(r.ids, [hexDe('letras-5'), hexDe('letras-4'), hexDe('letras-3')]);
    expect(r.hasMore, isTrue);
    final todos = almacen.queryIdsWithMore([
      Filter({
        '#t': ['tema', 'otro'],
        '#p': [ana, beto],
        'limit': 10,
      })
    ]);
    expect(todos.ids.toSet().length, 4);
    expect(todos.hasMore, isFalse);
    // Auth hint with two letters: a 1059 matching both turns
    // it on; if the second letter does not match, it does not.
    expect(
        almacen.hasAuthHidden([
          Filter({
            '#t': ['tema'],
            '#p': [ana]
          })
        ]),
        isFalse);
    almacen.save(conTags(
        6,
        [
          ['t', 'tema'],
          ['p', ana],
        ],
        kind: 1059));
    expect(
        almacen.hasAuthHidden([
          Filter({
            '#t': ['tema'],
            '#p': [ana]
          })
        ]),
        isTrue);
    expect(
        almacen.hasAuthHidden([
          Filter({
            '#t': ['tema'],
            '#p': [hexDe('nadie')]
          })
        ]),
        isFalse);
    almacen.close();
  });

  test('tag común + resto raro: maneja events, dedupe y hayMas', () async {
    final dir = await Directory.systemTemp.createTemp('consulta_tag_resto');
    addTearDown(() => dir.delete(recursive: true));
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    Event ev(int i, List<List<String>> tags,
            {int kind = 1, String autor = 'comun'}) =>
        Event(
          id: hexDe('resto-$i'),
          pubkey: hexDe(autor),
          createdAt: 1700000000 + i,
          kind: kind,
          tags: tags,
          content: 'nota $i',
          sig: hexDe('sig-resto-$i') + hexDe('sig2-resto-$i'),
        );
    // Common #t topic (12) against a rare rest: kinds[7]
    // only 2, rare author only 1. The newest kind 7 carries
    // two driver values: not duplicated, does not eat the
    // limit.
    for (var i = 0; i < 10; i++) {
      almacen.save(ev(i, [
        ['t', 'tema']
      ]));
    }
    almacen.save(ev(
        10,
        [
          ['t', 'tema'],
          ['t', 'otro'],
        ],
        kind: 7));
    almacen.save(ev(
        11,
        [
          ['t', 'tema']
        ],
        kind: 7));
    almacen.save(ev(
        12,
        [
          ['t', 'otro']
        ],
        autor: 'raro'));
    final porKind = almacen.queryIdsWithMore([
      Filter({
        'kinds': [7],
        '#t': ['tema', 'otro'],
        'limit': 1,
      })
    ]);
    expect(porKind.ids, [hexDe('resto-11')]);
    expect(porKind.hasMore, isTrue);
    final porAutor = almacen.queryIdsWithMore([
      Filter({
        'authors': [hexDe('raro')],
        '#t': ['tema', 'otro'],
        'limit': 10,
      })
    ]);
    expect(porAutor.ids, [hexDe('resto-12')]);
    expect(porAutor.hasMore, isFalse);
    // Empty rest and anonymous private: zero, without walking the tag.
    expect(
        almacen.queryIdsWithMore([
          Filter({
            'kinds': [6],
            '#t': ['tema'],
            'limit': 10,
          })
        ]).ids,
        isEmpty);
    almacen.save(ev(
        13,
        [
          ['t', 'tema'],
          ['p', hexDe('destino')],
        ],
        kind: 1059));
    expect(
        almacen.queryIdsWithMore([
          Filter({
            'kinds': [1059],
            '#t': ['tema'],
            'limit': 10,
          })
        ]).ids,
        isEmpty);
    // Dense control: kinds[1] + #t keeps returning the same.
    final denso = almacen.queryIdsWithMore([
      Filter({
        'kinds': [1],
        '#t': ['tema'],
        'limit': 3,
      })
    ]);
    expect(denso.ids, [hexDe('resto-9'), hexDe('resto-8'), hexDe('resto-7')]);
    expect(denso.hasMore, isTrue);
    almacen.close();
  });
}
