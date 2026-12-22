/// A NIP-45 count over several exact authors with common
/// kinds walks the pubkey index instead of the kind index
/// probing pubkeys with a row lookup per candidate
/// (sqlite_counts.dart, _countFrom); rare kinds keep the
/// planner's walk. The counts must stay exact either way:
/// many authors and kinds, the kind-4 gate (only its
/// authenticated author or `p` recipient), expiration and
/// since/until.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexOf(String s) => sha256.convert(utf8.encode(s)).toString();

Event ev(
  String name,
  String author,
  int kind,
  int createdAt, {
  List<List<String>> tags = const [],
}) => Event(
  id: hexOf(name),
  pubkey: hexOf(author),
  createdAt: createdAt,
  kind: kind,
  tags: tags,
  content: 'content $name',
  sig: hexOf('sig-$name') + hexOf('sig2-$name'),
);

void main() {
  test('many authors + common kinds: exact counts and gates', () async {
    final dir = await Directory.systemTemp.createTemp('count_authors_kinds');
    addTearDown(() => dir.delete(recursive: true));
    final store = SqliteStore.open('${dir.path}/relay.db');
    addTearDown(store.close);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Enough kind-1 rows that kinds[1] is common (over the
    // rarity cap in sqlite_counts.dart), from filler
    // authors outside the counted set.
    var at = now - 100000;
    for (var i = 0; i < 4200; i++) {
      store.save(ev('filler-$i', 'filler-${i % 50}', 1, at++));
    }
    // The counted authors: notes, reactions and a DM each,
    // one note carrying a future expiration.
    final authors = [for (var a = 0; a < 10; a++) 'author-$a'];
    for (final author in authors) {
      for (var i = 0; i < 3; i++) {
        store.save(ev('$author-note-$i', author, 1, at++));
      }
      store.save(ev('$author-reaction', author, 7, at++));
      store.save(
        ev(
          '$author-dm',
          author,
          4,
          at++,
          tags: [
            ['p', hexOf('author-0')],
          ],
        ),
      );
    }
    store.save(
      ev(
        'author-1-expiring',
        'author-1',
        1,
        at++,
        tags: [
          ['expiration', '${now + 3600}'],
        ],
      ),
    );
    final pubkeys = [for (final a in authors) hexOf(a)];

    int count(
      Map<String, Object?> filter, {
      Set<String> authenticated = const {},
    }) => store.count([Filter(filter)], authenticated: authenticated);

    // Common kinds over many authors (the forced walk):
    // 10 authors x 3 notes + the expiring one.
    expect(
      count({
        'authors': pubkeys,
        'kinds': [1],
      }),
      31,
    );
    expect(
      count({
        'authors': pubkeys,
        'kinds': [1, 6, 7],
      }),
      41,
    );
    expect(
      count({
        'authors': pubkeys,
        'kinds': [7],
      }),
      10,
    );
    // Absent authors among present ones change nothing.
    expect(
      count({
        'authors': [...pubkeys, hexOf('absent')],
        'kinds': [1],
      }),
      31,
    );
    // since/until bound the same walk.
    expect(
      count({
        'authors': pubkeys,
        'kinds': [1],
        'since': now - 100000 + 4250,
      }),
      1,
    );
    // Kind 4 stays gated on the forced walk too: anonymous
    // sees none, author-0 sees all ten as `p` recipient,
    // author-1 sees her own plus the one addressed to
    // author-0 only if she is author or recipient -- she
    // is author of one.
    expect(
      count({
        'authors': pubkeys,
        'kinds': [4],
      }),
      0,
    );
    expect(
      count(
        {
          'authors': pubkeys,
          'kinds': [1, 4],
        },
        authenticated: {hexOf('author-0')},
      ),
      41,
    );
    expect(
      count(
        {
          'authors': pubkeys,
          'kinds': [4],
        },
        authenticated: {hexOf('author-1')},
      ),
      1,
    );
    // One author and no-author shapes keep answering the
    // same through the planner.
    expect(
      count({
        'authors': [hexOf('author-1')],
        'kinds': [1],
      }),
      4,
    );
    expect(
      count({
        'kinds': [1],
      }),
      4231,
    );

    // Multi-filter counts take the same forced walk when
    // every filter names several authors with kinds: the
    // union of kinds decides rarity, overlaps between
    // filters count once.
    expect(
      store.count([
        Filter({
          'authors': pubkeys.sublist(0, 5),
          'kinds': [1],
        }),
        Filter({
          'authors': pubkeys.sublist(5),
          'kinds': [1],
        }),
      ]),
      31,
    );
    expect(
      store.count([
        Filter({
          'authors': pubkeys,
          'kinds': [1],
        }),
        Filter({
          'authors': pubkeys,
          'kinds': [7],
        }),
      ]),
      41,
    );
    expect(
      store.count([
        Filter({
          'authors': pubkeys,
          'kinds': [1],
        }),
        Filter({
          'authors': pubkeys,
          'kinds': [1],
        }),
      ]),
      31,
    );
    // A filter without authors in the mix keeps the
    // planner and still counts exactly.
    expect(
      store.count([
        Filter({
          'authors': pubkeys,
          'kinds': [1],
        }),
        Filter({
          'kinds': [7],
        }),
      ]),
      41,
    );

    // Records (NEG-OPEN) over the same shape: oldest
    // first, exact ids, limit cuts, kind 4 gated.
    final records = store.records(
      Filter({
        'authors': pubkeys,
        'kinds': [1],
      }),
      limit: 100,
    );
    expect(records.length, 31);
    final sorted = [...records]
      ..sort((a, b) {
        final byDate = a.$1.compareTo(b.$1);
        return byDate != 0 ? byDate : a.$2.compareTo(b.$2);
      });
    expect(records, sorted);
    expect(records.map((r) => r.$2).toSet(), {
      for (final author in authors)
        for (var i = 0; i < 3; i++) hexOf('$author-note-$i'),
      hexOf('author-1-expiring'),
    });
    expect(
      store
          .records(
            Filter({
              'authors': pubkeys,
              'kinds': [1],
            }),
            limit: 5,
          )
          .length,
      5,
    );
    expect(
      store
          .records(
            Filter({
              'authors': pubkeys,
              'kinds': [1, 4],
            }),
            limit: 100,
          )
          .length,
      31,
    );
    expect(
      store
          .records(
            Filter({
              'authors': pubkeys,
              'kinds': [1, 4],
            }),
            limit: 100,
            authenticated: {hexOf('author-0')},
          )
          .length,
      41,
    );
    // Rare kinds keep the planner's walk, same records.
    expect(
      store
          .records(
            Filter({
              'authors': pubkeys,
              'kinds': [7],
            }),
            limit: 100,
          )
          .length,
      10,
    );
  });
}
