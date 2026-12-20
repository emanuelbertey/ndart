/// Records for NIP-77 negentropy with a large limit fetch
/// the matching set unordered and sort in Dart when it
/// fits whole, instead of paying SQLite's sorter; one row
/// over the limit redoes the reply with the ordered query
/// so the cut still picks the oldest rows (sqlite_counts
/// .dart, records). Either way the records must be the
/// exact oldest-first (created_at, id) list, ties broken
/// by id, with the private-kind gate intact.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(String name, String author, int kind, int createdAt) => Event(
      id: hexOf(name),
      pubkey: hexOf(author),
      createdAt: createdAt,
      kind: kind,
      tags: const [],
      content: 'content $name',
      sig: hexOf('sig-$name') + hexOf('sig2-$name'),
    );

void main() {
  test('large-limit records: exact oldest-first, fit and over', () async {
    final dir = await Directory.systemTemp.createTemp('records_order');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // 700 notes from 20 authors, dates shuffled against
    // insertion order with many ties (7 notes share each
    // created_at), so neither walk order nor date alone
    // can produce the expected list.
    final expected = <(int, String)>[];
    for (var i = 0; i < 700; i++) {
      final at = now - 10000 + (i * 37 % 100) * 10;
      final name = 'note-$i';
      store.save(ev(name, 'author-${i % 20}', 1, at));
      expected.add((at, hexOf(name)));
    }
    // Private kind 4 from one of the authors: gated out
    // unless authenticated, on both record paths.
    for (var i = 0; i < 5; i++) {
      store.save(ev('dm-$i', 'author-0', 4, now - 500 + i));
    }
    expected.sort((a, b) {
      final byDate = a.$1.compareTo(b.$1);
      return byDate != 0 ? byDate : a.$2.compareTo(b.$2);
    });
    final authors = [for (var a = 0; a < 20; a++) hexOf('author-$a')];
    Filter notes() => Filter({
          'authors': authors,
          'kinds': [1]
        });

    // Fits whole under a large limit: unordered fetch,
    // Dart sort, exact list.
    expect(store.records(notes(), limit: 1000), expected);
    // Exactly at the limit still fits whole.
    expect(store.records(notes(), limit: 700), expected);
    // One over: the ordered query picks the oldest 699.
    expect(store.records(notes(), limit: 699), expected.sublist(0, 699));
    // Well over a large limit: oldest 600, not any 600.
    expect(store.records(notes(), limit: 600), expected.sublist(0, 600));
    // Small limit keeps the ordered cut.
    expect(store.records(notes(), limit: 5), expected.sublist(0, 5));

    // The kind-4 gate holds on the large-limit path:
    // invisible unauthenticated, visible to its author.
    final withDm = Filter({
      'authors': authors,
      'kinds': [1, 4]
    });
    expect(store.records(withDm, limit: 1000), expected);
    final own =
        store.records(withDm, limit: 1000, authenticated: {hexOf('author-0')});
    expect(own.length, 705);
    expect(own.sublist(0, 700), expected);
    expect(own.sublist(700).map((r) => r.$2),
        [for (var i = 0; i < 5; i++) hexOf('dm-$i')]);

    // An id that is not 64 chars (only reachable by saving
    // without event validation) cannot be sliced out of
    // the group_concat fetch: the row-stepping fallback
    // still answers the exact list, fitting and over.
    store.save(Event(
      id: 'short-id',
      pubkey: hexOf('author-0'),
      createdAt: now - 20000,
      kind: 1,
      tags: const [],
      content: 'short',
      sig: hexOf('sig-short') + hexOf('sig2-short'),
    ));
    final withShort = [(now - 20000, 'short-id'), ...expected];
    expect(store.records(notes(), limit: 1000), withShort);
    expect(store.records(notes(), limit: 600), withShort.sublist(0, 600));
  });

  test('concat records: radix, monotonic and negative-date paths', () async {
    final dir = await Directory.systemTemp.createTemp('records_concat');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // 3,000 notes over 30 authors, dates shuffled with
    // 10-way ties: over the radix threshold and neither
    // ascending nor descending in any index walk, so the
    // equal-date groups must come out ordered by id.
    final expected = <(int, String)>[];
    for (var i = 0; i < 3000; i++) {
      final at = now - 100000 + (i * 7919 % 300) * 10;
      final name = 'big-$i';
      store.save(ev(name, 'big-author-${i % 30}', 1, at));
      expected.add((at, hexOf(name)));
    }
    expected.sort((a, b) {
      final byDate = a.$1.compareTo(b.$1);
      return byDate != 0 ? byDate : a.$2.compareTo(b.$2);
    });
    final authors = [for (var a = 0; a < 30; a++) hexOf('big-author-$a')];
    expect(
        store.records(
            Filter({
              'authors': authors,
              'kinds': [1]
            }),
            limit: 10000),
        expected);
    // No authors: the kind walk is newest first, the
    // monotonic path, same exact list.
    expect(
        store.records(
            Filter({
              'kinds': [1]
            }),
            limit: 10000),
        expected);

    // A negative created_at (only reachable by saving
    // without event validation) does not scan as a plain
    // date: the ordered query answers, still exact.
    store.save(ev('negative', 'big-author-0', 1, -5));
    final withNegative = [(-5, hexOf('negative')), ...expected];
    expect(
        store.records(
            Filter({
              'kinds': [1]
            }),
            limit: 10000),
        withNegative);
  });
}
