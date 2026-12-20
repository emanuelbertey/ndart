/// Single-filter fast path in _queryWithMore: with one
/// filter and no search the dedup set and the final sort
/// are skipped because every SQL path already returns each
/// event once, ordered by created_at descending, id
/// ascending. These cases pin that guarantee where a
/// duplicate could sneak in: an event carrying two values
/// of the driving tag letter, two tag letters at once,
/// several kinds (kind branches) and the hasMore hint
/// from the extra row; several filters still deduplicate.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

void main() {
  test('one filter: unique, ordered, hasMore; many filters dedupe', () async {
    final dir = await Directory.systemTemp.createTemp('single_filter');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final author = hexOf('author-single');
    Event ev(int i, int kind, List<List<String>> tags) => Event(
          id: hexOf('single-$i'),
          pubkey: author,
          createdAt: 1700000000 + i,
          kind: kind,
          tags: tags,
          content: 'event $i',
          sig: hexOf('sig-single-$i') + hexOf('sig2-single-$i'),
        );
    final events = [
      // Carries both values of the driving letter.
      ev(0, 1, [
        ['t', 'alpha'],
        ['t', 'beta'],
        ['p', author],
      ]),
      ev(1, 1, [
        ['t', 'alpha'],
        ['p', author],
      ]),
      ev(2, 7, [
        ['t', 'beta'],
      ]),
      ev(3, 7, [
        ['t', 'alpha'],
        ['t', 'beta'],
        ['p', author],
      ]),
      ev(4, 1, [
        ['t', 'gamma'],
      ]),
    ];
    for (final e in events) {
      expect(store.save(e), isTrue);
    }
    List<String> idsOf(List<Filter> filters) =>
        store.queryIdsWithMore(filters).ids;

    // Multi-value driving letter: events 3, 2, 1, 0 once each.
    expect(
        idsOf([
          Filter({
            '#t': ['alpha', 'beta'],
            'limit': 100
          })
        ]),
        [events[3].id, events[2].id, events[1].id, events[0].id]);
    // Two letters: driver plus probed letter, still once each.
    expect(
        idsOf([
          Filter({
            '#t': ['alpha', 'beta'],
            '#p': [author],
            'limit': 100
          })
        ]),
        [events[3].id, events[1].id, events[0].id]);
    // Kind branches.
    expect(
        idsOf([
          Filter({
            'kinds': [1, 7],
            'limit': 100
          })
        ]),
        [for (final e in events.reversed) e.id]);
    // hasMore from the extra row, and its absence.
    final cut = store.queryIdsWithMore([
      Filter({'limit': 2})
    ]);
    expect(cut.ids, [events[4].id, events[3].id]);
    expect(cut.hasMore, isTrue);
    final whole = store.queryIdsWithMore([
      Filter({'limit': 100})
    ]);
    expect(whole.hasMore, isFalse);
    // limit 0: nothing served, hint unknown.
    final zero = store.queryIdsWithMore([
      Filter({'limit': 0})
    ]);
    expect(zero.ids, isEmpty);
    expect(zero.hasMore, isNull);
    // Several filters still deduplicate and merge in order.
    expect(
        idsOf([
          Filter({
            '#t': ['alpha'],
            'limit': 100
          }),
          Filter({
            '#t': ['beta'],
            'limit': 100
          }),
        ]),
        [events[3].id, events[2].id, events[1].id, events[0].id]);
    // Bytes path agrees with ids on the single-filter path.
    final bytes = store.queryBytesWithMore([
      Filter({
        '#t': ['alpha', 'beta'],
        'limit': 100
      })
    ]);
    expect([for (final e in bytes.events) e.id],
        [events[3].id, events[2].id, events[1].id, events[0].id]);
    expect(bytes.hasMore, isFalse);
  });
}
