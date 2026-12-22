/// Querying in SQL must give exactly the same as filtering
/// in Dart with Filter.matches: order, per-filter limit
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

String hexFrom(String s) => sha256.convert(utf8.encode(s)).toString();

Event synthetic(int i) => Event(
  id: hexFrom('ev-$i'),
  pubkey: hexFrom('autor-${i % 7}'),
  createdAt: 1700000000 + (i % 50), // created_at ties
  kind: [1, 1, 7, 2][i % 4],
  tags: [
    ['t', 'tema${i % 5}'],
    ['e', hexFrom('ev-${i % 13}')],
    ['p', hexFrom('autor-${(i + 1) % 7}')],
    ['d', 'doc${i % 3}'],
    ['expiration', '4102444800'],
  ],
  content: 'contenido $i',
  sig: hexFrom('sig-$i') + hexFrom('sig2-$i'),
);

List<String> expected(List<Event> all, List<Filter> filters) {
  final ordered = [...all]
    ..sort((a, b) {
      final c = b.createdAt.compareTo(a.createdAt);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  final seen = <String>{};
  final output = <String>[];
  for (final f in filters) {
    var taken = 0;
    for (final e in ordered) {
      if (f.limit != null && taken >= f.limit!) break;
      if (!f.matches(e)) continue;
      taken++;
      if (seen.add(e.id)) output.add(e.id);
    }
  }
  final byId = {for (final e in all) e.id: e};
  output.sort((a, b) {
    final c = byId[b]!.createdAt.compareTo(byId[a]!.createdAt);
    return c != 0 ? c : a.compareTo(b);
  });
  return output;
}

void main() {
  test('SQL == Dart in varied filters', () async {
    final dir = await Directory.systemTemp.createTemp('sql_query');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    final stored = <Event>[];
    for (var i = 0; i < 300; i++) {
      final e = synthetic(i);
      if (store.save(e)) stored.add(e);
    }
    final testCases = <List<Map<String, dynamic>>>[
      [{}],
      [
        {
          'kinds': [1],
          'limit': 10,
        },
      ],
      [
        {
          'authors': [hexFrom('autor-3').substring(0, 8)],
        },
      ],
      [
        {
          'ids': [hexFrom('ev-42').substring(0, 6), hexFrom('ev-7')],
        },
      ],
      [
        {
          'since': 1700000010,
          'until': 1700000020,
          'kinds': [1, 7],
        },
      ],
      // Several kinds: one branch per kind
      // (bench_kinds_valores.py), same result as Dart.
      [
        {
          'kinds': [1, 7],
          'limit': 10,
        },
      ],
      [
        {
          'kinds': [1, 7, 2],
          'since': 1700000040,
          'limit': 7,
        },
      ],
      [
        {
          'kinds': [7, 1, 1],
          'authors': [hexFrom('autor-2')],
          'limit': 5,
        },
      ],
      [
        {
          'kinds': [1, 9999],
          'limit': 3,
        },
      ],
      [
        {
          '#t': ['tema2'],
        },
      ],
      // Several values of one letter: one branch per value
      // (bench_tag_valores.py), same result as Dart.
      [
        {
          '#t': ['tema1', 'tema3'],
          'limit': 10,
        },
      ],
      [
        {
          '#t': ['tema0', 'tema2', 'tema4'],
          'kinds': [1],
          'until': 1700000030,
          'limit': 7,
        },
      ],
      [
        {
          '#t': ['tema1', 'noexiste'],
          'authors': [hexFrom('autor-2')],
          'limit': 5,
        },
      ],
      [
        {
          '#e': [hexFrom('ev-5')],
          '#p': [hexFrom('autor-1')],
        },
      ],
      // Several letters: the rarest drives and the others go
      // by primary key (bench_tag_letras.py), same result
      // as Dart.
      [
        {
          '#t': ['tema1', 'tema2'],
          '#p': [hexFrom('autor-1'), hexFrom('autor-2')],
          'limit': 10,
        },
      ],
      [
        {
          '#t': ['tema1'],
          '#d': ['doc1', 'doc2'],
          'kinds': [1],
          'until': 1700000030,
          'limit': 7,
        },
      ],
      [
        {
          '#e': [hexFrom('ev-5'), hexFrom('ev-6')],
          '#p': [hexFrom('autor-1')],
          '#t': ['tema0', 'tema3'],
        },
      ],
      [
        {
          '#t': ['tema1'],
          '#p': <String>[],
        },
      ],
      [
        {
          'kinds': [1],
          'limit': 5,
        },
        {
          '#t': ['tema1'],
          'limit': 5,
        },
      ],
      [
        {'ids': []},
      ],
      [
        {'kinds': [], 'limit': 3},
      ],
      [
        {'#t': []},
      ],
      [
        {
          'kinds': [1],
          'limit': 0,
        },
      ],
      [
        {
          'authors': [''],
        },
      ],
    ];
    for (final testCase in testCases) {
      final filters = [for (final f in testCase) Filter(f)];
      final obtained = [for (final e in store.query(filters)) e.id];
      expect(obtained, expected(stored, filters), reason: '$testCase');
    }
    store.close();

    // Reopening: the tag migration neither duplicates nor loses.
    final reopened = SqliteStore.open('${dir.path}/relay.db');
    final filters = [
      Filter({
        '#t': ['tema2'],
      }),
    ];
    expect([
      for (final e in reopened.query(filters)) e.id,
    ], expected(stored, filters));
    reopened.close();
  });

  test('migration: old database without event_tags backfills', () async {
    final dir = await Directory.systemTemp.createTemp('mig_query');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/vieja.db';
    final db = sqlite3.open(path);
    db.execute(
      'CREATE TABLE events (id TEXT PRIMARY KEY, pubkey TEXT, '
      'created_at INTEGER, kind INTEGER, tags TEXT, content TEXT, '
      'sig TEXT)',
    );
    db.execute('CREATE INDEX idx_events_pubkey ON events(pubkey)');
    for (var i = 0; i < 5; i++) {
      final e = synthetic(i);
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
    final store = SqliteStore.open(path);
    expect(
      store.query([
        Filter({
          '#t': ['tema1'],
        }),
      ]).length,
      1,
    );
    expect(
      store.query([
        Filter({
          'kinds': [1],
        }),
      ]).length,
      3,
    );
    store.close();
    final reopened = SqliteStore.open(path);
    expect(
      reopened.query([
        Filter({
          '#t': ['tema1'],
        }),
      ]).length,
      1,
    );
    reopened.close();
  });

  test(
    'migration: event_tags without created_at is completed and sorts',
    () async {
      final dir = await Directory.systemTemp.createTemp('sql_query_mig_tag');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/vieja.db';
      final db = sqlite3.open(path);
      // Schema from before event_tags.created_at, already at
      // user_version 2 (tags and expiration migrated).
      db.execute(
        'CREATE TABLE events (id TEXT PRIMARY KEY, pubkey TEXT, '
        'created_at INTEGER, kind INTEGER, tags TEXT, content TEXT, '
        'sig TEXT, expiration INTEGER)',
      );
      db.execute(
        'CREATE TABLE event_tags (event_id TEXT NOT NULL, '
        'name TEXT NOT NULL, value TEXT NOT NULL, '
        'PRIMARY KEY (event_id, name, value))',
      );
      db.execute(
        'CREATE INDEX idx_event_tags_name_value '
        'ON event_tags(name, value, event_id)',
      );
      for (var i = 0; i < 5; i++) {
        final e = synthetic(i);
        db.execute('INSERT INTO events VALUES (?, ?, ?, ?, ?, ?, ?, NULL)', [
          e.id,
          e.pubkey,
          e.createdAt,
          e.kind,
          jsonEncode([
            ['t', 'tema'],
          ]),
          e.content,
          e.sig,
        ]);
        db.execute('INSERT INTO event_tags VALUES (?, ?, ?)', [
          e.id,
          't',
          'tema',
        ]);
      }
      db.execute('PRAGMA user_version = 2');
      db.close();
      final store = SqliteStore.open(path);
      // Descending date order coming from the tag index:
      // synthetic(i) has created_at increasing with i.
      final ids = [
        for (final e in store.query([
          Filter({
            '#t': ['tema'],
            'limit': 3,
          }),
        ]))
          e.id,
      ];
      expect(ids, [synthetic(4).id, synthetic(3).id, synthetic(2).id]);
      store.close();
      final check = sqlite3.open(path);
      final dates = check.select(
        'SELECT created_at FROM event_tags ORDER BY created_at',
      );
      expect(
        [for (final f in dates) f['created_at']],
        [for (var i = 0; i < 5; i++) synthetic(i).createdAt],
      );
      final indices = check.select(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND tbl_name = 'event_tags'",
      );
      expect([
        for (final f in indices) f['name'],
      ], contains('idx_event_tags_name_value_created'));
      expect([
        for (final f in indices) f['name'],
      ], isNot(contains('idx_event_tags_name_value')));
      check.close();
    },
  );

  test(
    'tag with several values: dedupe between branches and hasMore',
    () async {
      final dir = await Directory.systemTemp.createTemp('tag_values_query');
      addTearDown(() => dir.delete(recursive: true));
      final store = SqliteStore.open('${dir.path}/relay.db');
      Event withTopics(int i, List<String> topics, {int kind = 1}) => Event(
        id: hexFrom('multi-$i'),
        pubkey: hexFrom('autor-multi'),
        createdAt: 1700000000 + i,
        kind: kind,
        tags: [
          for (final t in topics) ['t', t],
          if (kind == 1059) ['p', hexFrom('destinatario')],
        ],
        content: 'nota $i',
        sig: hexFrom('sig-multi-$i') + hexFrom('sig2-multi-$i'),
      );
      // The newest carries both values: it comes in both
      // branches and must come out only once, without eating
      // the limit.
      store.save(withTopics(5, ['tema', 'otro']));
      store.save(withTopics(4, ['tema']));
      store.save(withTopics(3, ['otro']));
      store.save(withTopics(2, ['tema', 'otro']));
      store.save(withTopics(1, ['ajeno']));
      final filter = Filter({
        '#t': ['tema', 'otro'],
        'limit': 3,
      });
      final r = store.queryIdsWithMore([filter]);
      expect(r.ids, [
        hexFrom('multi-5'),
        hexFrom('multi-4'),
        hexFrom('multi-3'),
      ]);
      expect(r.hasMore, isTrue);
      final texts = store.queryTextsWithMore([filter]);
      expect(texts.texts.length, 3);
      expect(texts.hasMore, isTrue);
      // Without a cutting limit: the 4 unique ones, hasMore false.
      final all = store.queryIdsWithMore([
        Filter({
          '#t': ['tema', 'otro'],
          'limit': 10,
        }),
      ]);
      expect(all.ids.toSet().length, 4);
      expect(all.hasMore, isFalse);
      // Auth hint: a 1059 with one of the values turns it on;
      // with unrelated values, it does not.
      expect(
        store.hasAuthHidden([
          Filter({
            '#t': ['tema', 'otro'],
          }),
        ]),
        isFalse,
      );
      store.save(withTopics(6, ['otro'], kind: 1059));
      expect(
        store.hasAuthHidden([
          Filter({
            '#t': ['tema', 'otro'],
          }),
        ]),
        isTrue,
      );
      expect(
        store.hasAuthHidden([
          Filter({
            '#t': ['ajeno', 'nada'],
          }),
        ]),
        isFalse,
      );
      store.close();
    },
  );

  test('several kinds: branches, order between kinds and hasMore', () async {
    final dir = await Directory.systemTemp.createTemp('kinds_query');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    Event fromKind(int i, int kind) => Event(
      id: hexFrom('kinds-$i'),
      pubkey: hexFrom('autor-kinds'),
      createdAt: 1700000000 + i,
      kind: kind,
      tags: const [],
      content: 'nota $i',
      sig: hexFrom('sig-kinds-$i') + hexFrom('sig2-kinds-$i'),
    );
    // Interleaved: the final order mixes the branches by date.
    store.save(fromKind(5, 7));
    store.save(fromKind(4, 1));
    store.save(fromKind(3, 30023));
    store.save(fromKind(2, 7));
    store.save(fromKind(1, 1));
    final filter = Filter({
      'kinds': [1, 7],
      'limit': 3,
    });
    final r = store.queryIdsWithMore([filter]);
    expect(r.ids, [hexFrom('kinds-5'), hexFrom('kinds-4'), hexFrom('kinds-2')]);
    expect(r.hasMore, isTrue);
    final texts = store.queryTextsWithMore([filter]);
    expect(texts.texts.length, 3);
    expect(texts.hasMore, isTrue);
    // A since that leaves out everything asked: zero, no hasMore.
    final empty = store.queryIdsWithMore([
      Filter({
        'kinds': [1, 7],
        'since': 1700000100,
        'limit': 3,
      }),
    ]);
    expect(empty.ids, isEmpty);
    expect(empty.hasMore, isFalse);
    // Without a cutting limit: the 4 of the requested kinds.
    final all = store.queryIdsWithMore([
      Filter({
        'kinds': [1, 7],
        'limit': 10,
      }),
    ]);
    expect(all.ids.length, 4);
    expect(all.hasMore, isFalse);
    store.close();
  });

  test('several tag letters: rare driver, dedupe and hasMore', () async {
    final dir = await Directory.systemTemp.createTemp('tag_letters_query');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    Event withTags(int i, List<List<String>> tags, {int kind = 1}) => Event(
      id: hexFrom('letras-$i'),
      pubkey: hexFrom('autor-letras'),
      createdAt: 1700000000 + i,
      kind: kind,
      tags: tags,
      content: 'nota $i',
      sig: hexFrom('sig-letras-$i') + hexFrom('sig2-letras-$i'),
    );
    final ana = hexFrom('ana');
    final beto = hexFrom('beto');
    // The newest carries two values of the non-driving
    // letter: the EXISTS does not duplicate it or eat the
    // limit.
    store.save(
      withTags(5, [
        ['t', 'tema'],
        ['p', ana],
        ['p', beto],
      ]),
    );
    store.save(
      withTags(4, [
        ['t', 'tema'],
        ['p', beto],
      ]),
    );
    store.save(
      withTags(3, [
        ['t', 'otro'],
        ['p', ana],
      ]),
    );
    store.save(
      withTags(2, [
        ['t', 'tema'],
        ['p', hexFrom('carla')],
      ]),
    );
    store.save(
      withTags(1, [
        ['t', 'tema'],
        ['p', ana],
      ]),
    );
    final filter = Filter({
      '#t': ['tema', 'otro'],
      '#p': [ana, beto],
      'limit': 3,
    });
    final r = store.queryIdsWithMore([filter]);
    expect(r.ids, [
      hexFrom('letras-5'),
      hexFrom('letras-4'),
      hexFrom('letras-3'),
    ]);
    expect(r.hasMore, isTrue);
    final all = store.queryIdsWithMore([
      Filter({
        '#t': ['tema', 'otro'],
        '#p': [ana, beto],
        'limit': 10,
      }),
    ]);
    expect(all.ids.toSet().length, 4);
    expect(all.hasMore, isFalse);
    // Auth hint with two letters: a 1059 matching both turns
    // it on; if the second letter does not match, it does not.
    expect(
      store.hasAuthHidden([
        Filter({
          '#t': ['tema'],
          '#p': [ana],
        }),
      ]),
      isFalse,
    );
    store.save(
      withTags(6, [
        ['t', 'tema'],
        ['p', ana],
      ], kind: 1059),
    );
    expect(
      store.hasAuthHidden([
        Filter({
          '#t': ['tema'],
          '#p': [ana],
        }),
      ]),
      isTrue,
    );
    expect(
      store.hasAuthHidden([
        Filter({
          '#t': ['tema'],
          '#p': [hexFrom('nadie')],
        }),
      ]),
      isFalse,
    );
    store.close();
  });

  test('common tag + rare rest: events drives, dedupe and hasMore', () async {
    final dir = await Directory.systemTemp.createTemp('tag_rest_query');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    Event ev(
      int i,
      List<List<String>> tags, {
      int kind = 1,
      String author = 'comun',
    }) => Event(
      id: hexFrom('resto-$i'),
      pubkey: hexFrom(author),
      createdAt: 1700000000 + i,
      kind: kind,
      tags: tags,
      content: 'nota $i',
      sig: hexFrom('sig-resto-$i') + hexFrom('sig2-resto-$i'),
    );
    // Common #t topic (12) against a rare rest: kinds[7]
    // only 2, rare author only 1. The newest kind 7 carries
    // two driver values: not duplicated, does not eat the
    // limit.
    for (var i = 0; i < 10; i++) {
      store.save(
        ev(i, [
          ['t', 'tema'],
        ]),
      );
    }
    store.save(
      ev(10, [
        ['t', 'tema'],
        ['t', 'otro'],
      ], kind: 7),
    );
    store.save(
      ev(11, [
        ['t', 'tema'],
      ], kind: 7),
    );
    store.save(
      ev(12, [
        ['t', 'otro'],
      ], author: 'raro'),
    );
    final byKind = store.queryIdsWithMore([
      Filter({
        'kinds': [7],
        '#t': ['tema', 'otro'],
        'limit': 1,
      }),
    ]);
    expect(byKind.ids, [hexFrom('resto-11')]);
    expect(byKind.hasMore, isTrue);
    final byAuthor = store.queryIdsWithMore([
      Filter({
        'authors': [hexFrom('raro')],
        '#t': ['tema', 'otro'],
        'limit': 10,
      }),
    ]);
    expect(byAuthor.ids, [hexFrom('resto-12')]);
    expect(byAuthor.hasMore, isFalse);
    // Empty rest and anonymous private: zero, without walking the tag.
    expect(
      store.queryIdsWithMore([
        Filter({
          'kinds': [6],
          '#t': ['tema'],
          'limit': 10,
        }),
      ]).ids,
      isEmpty,
    );
    store.save(
      ev(13, [
        ['t', 'tema'],
        ['p', hexFrom('destino')],
      ], kind: 1059),
    );
    expect(
      store.queryIdsWithMore([
        Filter({
          'kinds': [1059],
          '#t': ['tema'],
          'limit': 10,
        }),
      ]).ids,
      isEmpty,
    );
    // Dense control: kinds[1] + #t keeps returning the same.
    final dense = store.queryIdsWithMore([
      Filter({
        'kinds': [1],
        '#t': ['tema'],
        'limit': 3,
      }),
    ]);
    expect(dense.ids, [
      hexFrom('resto-9'),
      hexFrom('resto-8'),
      hexFrom('resto-7'),
    ]);
    expect(dense.hasMore, isTrue);
    store.close();
  });
}
