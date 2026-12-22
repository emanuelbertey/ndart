/// Filter.matches with values indexed in sets: the semantics
/// must be the same as scanning the lists (prefixes in
/// ids/authors, kinds, #x tags, NIP-50 search), also at the
/// edges: empty list matches nothing, value over 64 is never
/// a prefix of a hex64 and empty prefix matches everything.
library;

import 'package:ndart/search.dart';
import 'package:ndart/sql_query.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

Event event({
  List<List<String>> tags = const [],
  String content = 'Hola Mundo',
}) => Event(
  id: 'a' * 64,
  pubkey: 'b' * 64,
  createdAt: 1700000000,
  kind: 1,
  tags: tags,
  content: content,
  sig: '0' * 128,
);

void main() {
  group('ids/authors: exact, prefix and edges', () {
    test('exact hex64 matches, another hex64 does not', () {
      expect(
        Filter({
          'ids': ['a' * 64],
        }).matches(event()),
        isTrue,
      );
      expect(
        Filter({
          'ids': ['c' * 64],
        }).matches(event()),
        isFalse,
      );
      expect(
        Filter({
          'authors': ['b' * 64],
        }).matches(event()),
        isTrue,
      );
      expect(
        Filter({
          'authors': ['a' * 64],
        }).matches(event()),
        isFalse,
      );
    });

    test('short prefix still matches as prefix', () {
      expect(
        Filter({
          'ids': ['aaa'],
        }).matches(event()),
        isTrue,
      );
      expect(
        Filter({
          'ids': ['aab'],
        }).matches(event()),
        isFalse,
      );
      expect(
        Filter({
          'authors': ['bb', 'cc'],
        }).matches(event()),
        isTrue,
      );
    });

    test('empty prefix matches everything and empty list nothing', () {
      expect(
        Filter({
          'ids': [''],
        }).matches(event()),
        isTrue,
      );
      expect(Filter({'ids': <String>[]}).matches(event()), isFalse);
      expect(Filter({'authors': <String>[]}).matches(event()), isFalse);
    });

    test('value over 64 never matches', () {
      expect(
        Filter({
          'ids': ['a' * 65],
        }).matches(event()),
        isFalse,
      );
    });

    test('parse-time sets: exact values only, deduplicated', () {
      final f = Filter({
        'ids': ['a' * 64, 'a' * 64, 'aaa', 'c' * 65],
        'authors': ['b' * 64, 'bb'],
        'kinds': [7, 1, 7],
      });
      expect(f.exactIds, {'a' * 64});
      expect(f.exactAuthors, {'b' * 64});
      expect(f.kindsSet, {7, 1});
      final bare = Filter({});
      expect(bare.exactIds, isNull);
      expect(bare.exactAuthors, isNull);
      expect(bare.kindsSet, isNull);
      // Present but empty stays an empty set, not null:
      // the query paths tell absent from empty by it.
      final empty = Filter({'ids': <String>[], 'kinds': <int>[]});
      expect(empty.exactIds, isEmpty);
      expect(empty.kindsSet, isEmpty);
    });

    test('mix of exact and prefixes among 1,000 values', () {
      final many = [
        for (var i = 0; i < 999; i++) i.toRadixString(16).padLeft(64, '0'),
        'b' * 64,
      ];
      expect(Filter({'authors': many}).matches(event()), isTrue);
      expect(
        Filter({'authors': many.sublist(0, 999)}).matches(event()),
        isFalse,
      );
    });
  });

  group('kinds, since/until, tags and search', () {
    test('empty kinds does not match, present does', () {
      expect(Filter({'kinds': <int>[]}).matches(event()), isFalse);
      expect(
        Filter({
          'kinds': [7, 1],
        }).matches(event()),
        isTrue,
      );
      expect(
        Filter({
          'kinds': [7],
        }).matches(event()),
        isFalse,
      );
    });

    test('since/until inclusive', () {
      expect(Filter({'since': 1700000000}).matches(event()), isTrue);
      expect(Filter({'until': 1700000000}).matches(event()), isTrue);
      expect(Filter({'since': 1700000001}).matches(event()), isFalse);
    });

    test('tag #x against any event value', () {
      final e = event(
        tags: [
          ['p', 'c' * 64],
          ['p', 'd' * 64],
          ['t', 'tema'],
          ['solo'],
        ],
      );
      expect(
        Filter({
          '#p': ['d' * 64],
        }).matches(e),
        isTrue,
      );
      expect(
        Filter({
          '#p': ['e' * 64],
        }).matches(e),
        isFalse,
      );
      expect(
        Filter({
          '#t': ['tema'],
          '#p': ['c' * 64],
        }).matches(e),
        isTrue,
      );
      expect(
        Filter({
          '#t': ['otro'],
        }).matches(e),
        isFalse,
      );
      expect(Filter({'#p': <String>[]}).matches(e), isFalse);
    });

    test('tags: same result scanning or with cached sets', () {
      // The first two tag queries on an event
      // scan directly and from the third the sets are cached
      // per letter; the result cannot change
      // when crossing that threshold, nor for a letter first asked
      // on the cached path.
      final e = event(
        tags: [
          ['p', 'c' * 64],
          ['t', 'Bitcoin'],
          ['e', 'd' * 64],
          ['solo'],
        ],
      );
      final testCases = <(Map<String, dynamic>, bool)>[
        (
          {
            '#t': ['bitcoin'],
          },
          true,
        ),
        (
          {
            '#t': ['BITCOIN'],
          },
          true,
        ),
        (
          {
            '#t': ['otro'],
          },
          false,
        ),
        (
          {
            '#p': ['c' * 64],
          },
          true,
        ),
        (
          {
            '#p': ['e' * 64],
          },
          false,
        ),
        ({'#p': <String>[]}, false),
        (
          {
            '#x': ['c' * 64],
          },
          false,
        ),
        (
          {
            '#e': ['d' * 64],
            '#t': ['bitcoin'],
          },
          true,
        ),
        (
          {
            '#e': ['d' * 64],
            '#t': ['otro'],
          },
          false,
        ),
        (
          {
            '#s': ['solo'],
          },
          false,
        ),
      ];
      // Two laps over the same event: the first
      // crosses the threshold on the way, the second already goes
      // entirely through the cached sets.
      for (var lap = 0; lap < 2; lap++) {
        for (final (raw, expected) in testCases) {
          expect(Filter(raw).matches(e), expected, reason: 'lap $lap, $raw');
        }
      }
    });

    test('duplicate values are deduplicated without changing semantics', () {
      final f = Filter({
        'ids': ['a' * 64, 'a' * 64, 'c' * 64, 'a' * 64],
        'authors': ['b' * 64, 'b' * 64],
        'kinds': [1, 1, 7, 1],
        '#t': ['tema', 'tema', 'otro'],
        'search': 'hola hola mundo hola',
      });
      expect(f.ids, ['a' * 64, 'c' * 64]);
      expect(f.authors, ['b' * 64]);
      expect(f.kinds, [1, 7]);
      expect(f.tagFilters['t'], ['tema', 'otro']);
      expect(f.terms, ['hola', 'mundo']);
      expect(searchTerms('Nota nota NOTA'), ['nota']);
      expect(
        f.matches(
          event(
            tags: [
              ['t', 'tema'],
            ],
          ),
        ),
        isTrue,
      );
      // Empty list stays empty (matches nothing), does not disappear.
      expect(Filter({'ids': <String>[]}).ids, isEmpty);
      expect(Filter({'kinds': <int>[]}).kinds, isEmpty);
    });

    test('SQL: exact hex64 goes by IN, prefix by range, >64 nothing', () {
      // The NIP-40 expiration condition goes first in every
      // variant, with its parameter (fixed now for the test).
      final exactOnes = filterToSql(
        Filter({
          'ids': ['a' * 64, 'b' * 64, 'a' * 64],
        }),
        nowSeconds: 123,
      );
      expect(exactOnes.where, contains('events.expiration >= ?'));
      expect(exactOnes.where, contains('id IN (?, ?)'));
      expect(exactOnes.params, [123, 'a' * 64, 'b' * 64]);

      final prefix = filterToSql(
        Filter({
          'authors': ['bb'],
        }),
        nowSeconds: 123,
      );
      expect(prefix.where, contains('pubkey >= ? AND pubkey < ?'));
      expect(prefix.params, [123, 'bb', 'bc']);

      final mixed = filterToSql(
        Filter({
          'ids': ['a' * 64, 'bb', 'c' * 65],
        }),
        nowSeconds: 123,
      );
      expect(mixed.where, contains('id IN (?)'));
      expect(mixed.where, contains('id >= ? AND id < ?'));
      expect(mixed.params, [123, 'a' * 64, 'bb', 'bc']);

      final impossible = filterToSql(
        Filter({
          'ids': ['c' * 65],
        }),
        nowSeconds: 123,
      );
      expect(impossible.where, contains('AND 0'));
      expect(impossible.params, [123]);
    });

    test('SQL: exact variants with search, tags and authors', () {
      // filterToSql reuses the terms already parsed by the
      // filter, caches placeholders by count and builds
      // variants adding the repeated LIKE suffix: the
      // output must be byte for byte the old one.
      // Unary `+`: same condition, but that term is not
      // indexable, so no MULTI-INDEX OR over expiration
      // (sql_query.dart, test/expiration_plan_test.dart).
      const expiration =
          '(+events.expiration IS NULL OR '
          'events.expiration >= ?)';
      const like = "events.content LIKE ? ESCAPE '\\'";
      final q = filterToSql(
        Filter({
          'authors': ['b' * 64],
          'kinds': [1, 2],
          'since': 5,
          '#t': ['x', 'y'],
          'search': 'Hola "mundo" %_',
        }),
        nowSeconds: 123,
      );
      expect(
        q.where,
        '$expiration AND (pubkey IN (?)) AND kind IN (?, ?) AND '
        'events.created_at >= ? AND id IN (SELECT event_id FROM '
        'event_tags WHERE name = ? AND value IN (?, ?)) AND $like '
        'AND $like AND $like',
      );
      expect(q.params, [
        123,
        'b' * 64,
        1,
        2,
        5,
        't',
        'x',
        'y',
        '%hola%',
        '%"mundo"%',
        r'%\%\_%',
      ]);
      expect(
        q.whereWithoutSearch,
        q.where.substring(0, q.where.length - ' AND $like'.length * 3),
      );
      expect(q.paramsWithoutSearch, q.params.sublist(0, 8));
      expect(
        q.whereWithoutTags,
        '$expiration AND (pubkey IN (?)) AND kind IN (?, ?) AND '
        'events.created_at >= ? AND $like AND $like AND $like',
      );
      expect(q.paramsWithoutTags, [
        123,
        'b' * 64,
        1,
        2,
        5,
        '%hola%',
        '%"mundo"%',
        r'%\%\_%',
      ]);
      expect(
        q.whereWithoutKinds,
        '$expiration AND (pubkey IN (?)) AND '
        'events.created_at >= ? AND id IN (SELECT event_id FROM '
        'event_tags WHERE name = ? AND value IN (?, ?)) AND $like '
        'AND $like AND $like',
      );
      expect(q.paramsWithoutKinds, [
        123,
        'b' * 64,
        5,
        't',
        'x',
        'y',
        '%hola%',
        '%"mundo"%',
        r'%\%\_%',
      ]);
      expect(q.terms, ['hola', '"mundo"', '%_']);
      expect(q.relevanceParams, q.terms);
      expect(q.matchFts, '"hola" AND """mundo"""');
      expect(q.tagLetters.length, 1);
      expect(q.tagLetters.single.$1, 't');
      expect(q.tagLetters.single.$2, ['x', 'y']);
      expect(q.kindBranches, [1, 2]);
      expect(q.exactAuthors, isTrue);
      const term =
          '(length(events.content) - '
          'length(replace(lower(events.content), ?, \'\')))';
      expect(q.relevance, '$term + $term + $term');
      // Without exact ids there is no exactAuthors; empty prefix adds
      // no condition; empty tag nulls tagLetters.
      expect(
        filterToSql(
          Filter({
            'ids': ['a' * 64],
            'authors': ['b' * 64],
          }),
          nowSeconds: 1,
        ).exactAuthors,
        isFalse,
      );
      final empty = filterToSql(
        Filter({
          'ids': [''],
        }),
        nowSeconds: 1,
      );
      expect(empty.where, expiration);
      expect(empty.params, [1]);
      final emptyTag = filterToSql(
        Filter({
          '#t': <String>[],
          '#p': ['b' * 64],
        }),
        nowSeconds: 1,
      );
      expect(emptyTag.tagLetters, isEmpty);
      expect(emptyTag.where, contains('AND 0 AND'));
    });

    test('search case-insensitive, all terms', () {
      expect(Filter({'search': 'hola mundo'}).matches(event()), isTrue);
      expect(Filter({'search': 'hola chau'}).matches(event()), isFalse);
      // Second filter on the same event: reuses the cache.
      final e = event();
      expect(Filter({'search': 'HOLA'}).matches(e), isTrue);
      expect(Filter({'search': 'mundo'}).matches(e), isTrue);
    });

    test('search with n-gram index: same exact semantics', () {
      // The index is built from the third distinct term on
      // the same event; from then on it is a prefilter and `contains`
      // confirms. Present, absent with common n-grams,
      // 1- and 2-character terms and unicode must give
      // the same as scanning.
      final e = event(content: 'Hola mundo, hola ñandú 🦩 palabra');
      bool search(String s) => Filter({'search': s}).matches(e);
      expect(search('chau'), isFalse); // scan 1
      expect(search('hola'), isTrue); // scan 2
      // From here the index rules.
      expect(search('mundo'), isTrue);
      expect(search('holamundo'), isFalse); // common n-grams, absent
      expect(search('ñandú'), isTrue);
      expect(search('ñandúx'), isFalse);
      expect(search('🦩'), isTrue); // surrogate pair: 2-term
      expect(search('x'), isFalse); // 1-term, absent
      expect(search('o'), isTrue); // 1-term, present
      expect(search('ho'), isTrue); // 2-term, present
      expect(search('hz'), isFalse); // 2-term, absent
      expect(search('palabra'), isTrue);
      expect(search('palabras'), isFalse);
      // Many distinct absent terms: none matches.
      for (var i = 0; i < 50; i++) {
        expect(search('ausente$i'), isFalse);
      }
      // And a present one after the burst still matches.
      expect(search('mundo palabra'), isTrue);
    });

    test(
      'the raw map is not retained: mutating it does not change the filter',
      () {
        // Unknown keys and duplicates are dropped when parsing
        // (banco/bench_filtro_crudo.py: retaining the raw left
        // ~2.4 MB of live filler per connection); the filter keeps
        // only the parsed fields, so touching the source map
        // afterwards does not alter it.
        final raw = <String, dynamic>{
          'kinds': [1],
          'ids': ['a' * 64, 'a' * 64],
          'relleno': 'x' * 12000,
        };
        final filter = Filter(raw);
        raw['kinds'] = [2];
        (raw['ids'] as List).clear();
        expect(filter.kinds, [1]);
        expect(filter.ids, ['a' * 64]);
        expect(filter.matches(event()), isTrue);
      },
    );

    test('withoutDuplicates: copies of the same filter become one', () {
      // banco/bench_filtros_repetidos.py: 10 copies paid 10
      // SELECTs in the REQ and an OR x10 in the exact COUNT.
      final base = {
        'kinds': [1, 7],
        'authors': ['b' * 64, 'c' * 64],
        '#t': ['tema', 'otro'],
        'since': 100,
        'limit': 5,
      };
      final reordered = {
        'kinds': [7, 1, 1],
        'authors': ['c' * 64, 'b' * 64],
        '#t': ['otro', 'tema'],
        'since': 100,
        'limit': 5,
      };
      final differentLimit = {...base, 'limit': 6};
      final withoutKinds = {...base}..remove('kinds');
      final emptyKinds = {...base, 'kinds': <int>[]};
      final unique = Filter.withoutDuplicates([
        Filter(base),
        Filter(reordered),
        Filter(differentLimit),
        Filter(withoutKinds),
        Filter(emptyKinds),
        Filter(base),
      ]);
      // Copy and reordered go out; different limit, no kinds and
      // empty kinds are distinct filters (match differently).
      expect(unique.length, 4);
      expect(unique.first.limit, 5);
      // search: case/spaces do not change semantics.
      expect(
        Filter.withoutDuplicates([
          Filter({'search': 'Hola  Mundo'}),
          Filter({'search': 'mundo hola'}),
          Filter({'search': 'hola'}),
        ]).length,
        2,
      );
      // 0/1 filters: the list passes as is.
      final one = [
        Filter({
          'kinds': [1],
        }),
      ];
      expect(identical(Filter.withoutDuplicates(one), one), isTrue);
      expect(Filter.withoutDuplicates(const []), isEmpty);
    });

    test('sameAs: exact, prefixes and long compare as sets', () {
      // The fast path uses the hex64 sets from parsing;
      // with prefixes or >64 values mixed it falls to the list.
      // In every case order does not matter and a different
      // value (or absent vs empty) is another filter.
      final exact = 'a' * 64;
      final otherExact = 'b' * 64;
      final length = 'c' * 65;
      expect(
        Filter({
          'authors': [exact, otherExact],
        }).sameAs(
          Filter({
            'authors': [otherExact, exact],
          }),
        ),
        isTrue,
      );
      expect(
        Filter({
          'authors': [exact, 'abcd', length],
        }).sameAs(
          Filter({
            'authors': [length, exact, 'abcd'],
          }),
        ),
        isTrue,
      );
      expect(
        Filter({
          'authors': [exact, 'abcd'],
        }).sameAs(
          Filter({
            'authors': [exact, 'abce'],
          }),
        ),
        isFalse,
      );
      expect(
        Filter({
          'ids': [length],
        }).sameAs(
          Filter({
            'ids': ['c' * 64],
          }),
        ),
        isFalse,
      );
      expect(Filter({'authors': <String>[]}).sameAs(Filter({})), isFalse);
      expect(
        Filter({
          'authors': ['abcd', 'efgh'],
        }).sameAs(
          Filter({
            'authors': ['efgh', 'abcd'],
          }),
        ),
        isTrue,
      );
    });

    test('one-pass parsing: same fields as the reference', () {
      // Reference: the old parsing (map/toSet/toList per
      // field, #t deduplicated twice). The new one builds
      // list and index together; the observable fields and
      // matches must be identical, also with
      // non-string values (toString), prefixes and repeated
      // long ones beyond the auxiliary set threshold,
      // double kinds/since and #x in null.
      List<String>? listRef(Map<String, dynamic> raw, String key) =>
          (raw[key] as List?)?.map((e) => e.toString()).toSet().toList();
      Map<String, List<String>> tagsRef(Map<String, dynamic> raw) => {
        for (final input in raw.entries)
          if (input.key.startsWith('#') && input.key.length == 2)
            input.key[1]: input.key == '#t'
                ? (listRef(raw, input.key) ?? const [])
                      .map((v) => v.toLowerCase())
                      .toSet()
                      .toList()
                : listRef(raw, input.key) ?? const [],
      };
      final rawItems = <Map<String, dynamic>>[
        {},
        {
          'kinds': [1, 1.0, 7.9, 1],
          'limit': 20.0,
          'since': 100.5,
        },
        {
          'ids': ['a' * 64, 'aa', 'a' * 64, 'aa', 'c' * 65, 'c' * 65, 42, null],
          'authors': [for (var i = 0; i < 40; i++) 'p${i % 25}'],
        },
        {
          '#t': ['Bitcoin', 'bitcoin', 'BITCOIN', 'Nostr', 'nostr'],
          '#p': null,
          '#e': ['x', 'x', 7],
          '#': ['ignorado'],
          '#larga': ['ignorado'],
          'desconocida': 'relleno',
        },
        {'search': 'Hola hola MUNDO include:spam  mundo'},
        {'ids': <String>[], 'kinds': <int>[], '#t': <String>[]},
      ];
      for (final raw in rawItems) {
        final f = Filter(raw);
        expect(f.ids, listRef(raw, 'ids'), reason: '$raw');
        expect(f.authors, listRef(raw, 'authors'), reason: '$raw');
        expect(
          f.kinds,
          (raw['kinds'] as List?)
              ?.map((k) => (k as num).toInt())
              .toSet()
              .toList(),
          reason: '$raw',
        );
        expect(f.since, (raw['since'] as num?)?.toInt());
        expect(f.limit, (raw['limit'] as num?)?.toInt());
        expect(f.tagFilters, tagsRef(raw), reason: '$raw');
      }
      // Malformed: throws on the same field as before (ids
      // before kinds, kinds before #x).
      expect(
        () => Filter({'ids': 'no-lista', 'kinds': 'no-lista'}),
        throwsA(isA<TypeError>()),
      );
      expect(
        () => Filter({
          'kinds': ['uno'],
          '#p': 'no-lista',
        }),
        throwsA(isA<TypeError>()),
      );
      expect(() => Filter({'since': 'ayer'}), throwsA(isA<TypeError>()));
      expect(() => Filter({'search': 42}), throwsA(isA<TypeError>()));
    });

    test('search with index: content shorter than the term', () {
      final e = event(content: 'ab');
      bool search(String s) => Filter({'search': s}).matches(e);
      expect(search('a'), isTrue);
      expect(search('b'), isTrue);
      expect(search('abc'), isFalse);
      expect(search('ab'), isTrue);
      expect(search('ba'), isFalse);
      expect(search(''), isTrue); // no terms: does not filter
    });
  });
}
