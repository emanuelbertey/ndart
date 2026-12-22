/// FTS5 trigram index for NIP-50 `search`
/// (sqlite_store.dart, migrateSearch): an old database without
/// index is indexed on open, deleted stuff leaves search
/// (DELETE trigger), and semantics stay literal
/// substring: short term without trigrams, punctuation and accents.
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

Event note(String id, String content, {int createdAt = 1700000000}) => Event(
  id: hexFrom(id),
  pubkey: hexFrom('autor'),
  createdAt: createdAt,
  kind: 1,
  tags: const [],
  content: content,
  sig: hexFrom('sig-$id') + hexFrom('sig2-$id'),
);

List<String> search(SqliteStore store, String search) => [
  for (final e in store.query([
    Filter({'search': search}),
  ]))
    e.content,
];

void main() {
  test(
    'old database without FTS is indexed on open and searches the same',
    () async {
      final dir = await Directory.systemTemp.createTemp('fts_search');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/vieja.db';
      // Current schema but without events_fts or triggers, like a
      // database from before the index.
      final db = sqlite3.open(path);
      db.execute(
        'CREATE TABLE events (id TEXT PRIMARY KEY, '
        'pubkey TEXT NOT NULL, created_at INTEGER NOT NULL, '
        'kind INTEGER NOT NULL, tags TEXT NOT NULL, '
        'content TEXT NOT NULL, sig TEXT NOT NULL, '
        'expiration INTEGER)',
      );
      for (final e in [
        note('a', 'el mate amargo'),
        note('b', 'tereré frío, 100% real'),
        note('c', 'sin eso'),
      ]) {
        db.execute('INSERT INTO events VALUES (?, ?, ?, ?, ?, ?, ?, NULL)', [
          e.id,
          e.pubkey,
          e.createdAt,
          e.kind,
          '[]',
          e.content,
          e.sig,
        ]);
      }
      db.close();

      final store = SqliteStore.open(path);
      expect(search(store, 'MATE'), ['el mate amargo']);
      expect(search(store, 'tereré'), ['tereré frío, 100% real']);
      // Literal punctuation and short term (without trigrams).
      expect(search(store, '100%'), ['tereré frío, 100% real']);
      expect(search(store, 'fr'), ['tereré frío, 100% real']);
      expect(
        store.count([
          Filter({'search': 'mate'}),
        ]),
        1,
      );

      // New stuff enters the index and deleted stuff leaves.
      final fresh = note('d', 'mate nuevo', createdAt: 1700000100);
      expect(store.save(fresh), isTrue);
      expect(search(store, 'mate'), contains('mate nuevo'));
      store.applyDeletion(
        Event(
          id: hexFrom('borrado'),
          pubkey: fresh.pubkey,
          createdAt: 1700000200,
          kind: 5,
          tags: [
            ['e', fresh.id],
          ],
          content: '',
          sig: hexFrom('sig-b') + hexFrom('sig2-b'),
        ),
      );
      expect(search(store, 'mate'), ['el mate amargo']);
      store.close();

      // Reopen: the index already exists, it is not rebuilt and nothing
      // is lost.
      final reopened = SqliteStore.open(path);
      expect(search(reopened, 'mate'), ['el mate amargo']);
      reopened.close();
    },
  );

  test('recent window: common bounds, rare old goes to exact', () async {
    final dir = await Directory.systemTemp.createTemp('search_window');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    // The most relevant of all falls outside the 1,000 window
    // (small limit): ranking the 2,100 matches is
    // the cost the window bounds (bench_busqueda.py).
    expect(
      store.save(
        note(
          'viejo',
          'comun comun comun comun quirquincho',
          createdAt: 1700000000,
        ),
      ),
      isTrue,
    );
    for (var i = 0; i < 2099; i++) {
      store.save(note('n$i', 'nota comun $i', createdAt: 1700000001 + i));
    }
    store.flushSearchIndex();
    final r = store.queryWithMore([
      Filter({'search': 'comun', 'limit': 10}),
    ]);
    expect(r.events.length, 10);
    expect(r.hasMore, isTrue);
    expect(
      r.events.map((e) => e.content),
      isNot(contains('comun comun comun comun quirquincho')),
    );
    // Common short term: same window path.
    final short = store.queryWithMore([
      Filter({'search': 'co', 'limit': 10}),
    ]);
    expect(short.events.length, 10);
    expect(short.hasMore, isTrue);
    // Rare and old: the window does not reach and exact FTS
    // finds it anyway, without losing it to the window.
    expect(search(store, 'quirquincho'), [
      'comun comun comun comun quirquincho',
    ]);
    store.close();
  });

  test('encrypted kinds are not FTS-indexed, notes still are', () async {
    final dir = await Directory.systemTemp.createTemp('fts_encrypted');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    Event ofKind(String id, int kind, String content) => Event(
      id: hexFrom(id),
      pubkey: hexFrom('autor'),
      createdAt: 1700000000,
      kind: kind,
      tags: const [],
      content: content,
      sig: hexFrom('sig-$id') + hexFrom('sig2-$id'),
    );
    // Gift wrap ciphertext and a note with the same term:
    // search finds the note, never the wrap (its content
    // is ciphertext; indexing it was ~91% of ingest cost).
    expect(store.save(ofKind('wrap', 1059, 'ciphertextquirquincho')), isTrue);
    expect(store.save(note('nota', 'quirquincho en la nota')), isTrue);
    expect(search(store, 'quirquincho'), ['quirquincho en la nota']);
    store.close();
  });

  test('deferred: search misses inside the window, hits after flush', () async {
    final dir = await Directory.systemTemp.createTemp('fts_deferred');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    store.save(note('d1', 'el zorro marron'));
    // Stored and readable by id at once, but the search
    // index has not been fed yet (default 1 s window):
    // the exact fallback may still find it, so assert on
    // the queue instead of the search result.
    expect(
      store.db.select('SELECT count(*) FROM fts_pending').first.values.first,
      1,
    );
    store.flushSearchIndex();
    expect(
      store.db.select('SELECT count(*) FROM fts_pending').first.values.first,
      0,
    );
    expect(search(store, 'zorro'), ['el zorro marron']);
    // Deleted while pending: never indexed, no error.
    final gone = note('d2', 'el puma gris');
    store.save(gone);
    store.db.execute('DELETE FROM events WHERE id = ?', [gone.id]);
    store.flushSearchIndex();
    expect(search(store, 'puma'), isEmpty);
  });

  test('deferred: close flushes, reopen finds it', () async {
    final dir = await Directory.systemTemp.createTemp('fts_close');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/relay.db';
    final store = SqliteStore.open(path);
    store.save(note('c1', 'la nutria nadadora'));
    store.close();
    final reopened = SqliteStore.open(path);
    addTearDown(reopened.close);
    expect(search(reopened, 'nutria'), ['la nutria nadadora']);
  });
}
