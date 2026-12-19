/// Filter.coincide con valores indexados en sets: la semántica
/// tiene que ser la misma que escanear las listas (prefijos en
/// ids/authors, kinds, tags #x, search NIP-50), también en los
/// bordes: lista vacía no matchea nada, valor de más de 64 nunca
/// es prefijo de un hex64 y prefijo vacío matchea todo.
library;

import 'package:ndart/search.dart';
import 'package:ndart/sql_query.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:test/test.dart';

Event evento(
        {List<List<String>> tags = const [], String content = 'Hola Mundo'}) =>
    Event(
      id: 'a' * 64,
      pubkey: 'b' * 64,
      createdAt: 1700000000,
      kind: 1,
      tags: tags,
      content: content,
      sig: '0' * 128,
    );

void main() {
  group('ids/authors: exacto, prefijo y bordes', () {
    test('hex64 exacto matchea, otro hex64 no', () {
      expect(
          Filter({
            'ids': ['a' * 64]
          }).matches(evento()),
          isTrue);
      expect(
          Filter({
            'ids': ['c' * 64]
          }).matches(evento()),
          isFalse);
      expect(
          Filter({
            'authors': ['b' * 64]
          }).matches(evento()),
          isTrue);
      expect(
          Filter({
            'authors': ['a' * 64]
          }).matches(evento()),
          isFalse);
    });

    test('prefijo corto sigue matcheando como prefijo', () {
      expect(
          Filter({
            'ids': ['aaa']
          }).matches(evento()),
          isTrue);
      expect(
          Filter({
            'ids': ['aab']
          }).matches(evento()),
          isFalse);
      expect(
          Filter({
            'authors': ['bb', 'cc']
          }).matches(evento()),
          isTrue);
    });

    test('prefijo vacío matchea todo y lista vacía nada', () {
      expect(
          Filter({
            'ids': ['']
          }).matches(evento()),
          isTrue);
      expect(Filter({'ids': <String>[]}).matches(evento()), isFalse);
      expect(Filter({'authors': <String>[]}).matches(evento()), isFalse);
    });

    test('valor de más de 64 nunca matchea', () {
      expect(
          Filter({
            'ids': ['a' * 65]
          }).matches(evento()),
          isFalse);
    });

    test('mezcla de exactos y prefijos entre 1.000 valores', () {
      final muchos = [
        for (var i = 0; i < 999; i++) i.toRadixString(16).padLeft(64, '0'),
        'b' * 64,
      ];
      expect(Filter({'authors': muchos}).matches(evento()), isTrue);
      expect(Filter({'authors': muchos.sublist(0, 999)}).matches(evento()),
          isFalse);
    });
  });

  group('kinds, since/until, tags y search', () {
    test('kinds vacío no matchea, presente sí', () {
      expect(Filter({'kinds': <int>[]}).matches(evento()), isFalse);
      expect(
          Filter({
            'kinds': [7, 1]
          }).matches(evento()),
          isTrue);
      expect(
          Filter({
            'kinds': [7]
          }).matches(evento()),
          isFalse);
    });

    test('since/until inclusivos', () {
      expect(Filter({'since': 1700000000}).matches(evento()), isTrue);
      expect(Filter({'until': 1700000000}).matches(evento()), isTrue);
      expect(Filter({'since': 1700000001}).matches(evento()), isFalse);
    });

    test('tag #x contra cualquier valor del evento', () {
      final e = evento(tags: [
        ['p', 'c' * 64],
        ['p', 'd' * 64],
        ['t', 'tema'],
        ['solo'],
      ]);
      expect(
          Filter({
            '#p': ['d' * 64]
          }).matches(e),
          isTrue);
      expect(
          Filter({
            '#p': ['e' * 64]
          }).matches(e),
          isFalse);
      expect(
          Filter({
            '#t': ['tema'],
            '#p': ['c' * 64]
          }).matches(e),
          isTrue);
      expect(
          Filter({
            '#t': ['otro']
          }).matches(e),
          isFalse);
      expect(Filter({'#p': <String>[]}).matches(e), isFalse);
    });

    test('tags: mismo resultado escaneando o con conjuntos cacheados', () {
      // Las dos primeras consultas de tags sobre un evento
      // escanean directo y desde la tercera se cachean los
      // conjuntos por letra; el resultado no puede cambiar
      // al cruzar ese umbral, ni por letra pedida recién
      // en el camino cacheado.
      final e = evento(tags: [
        ['p', 'c' * 64],
        ['t', 'Bitcoin'],
        ['e', 'd' * 64],
        ['solo'],
      ]);
      final casos = <(Map<String, dynamic>, bool)>[
        (
          {
            '#t': ['bitcoin']
          },
          true
        ),
        (
          {
            '#t': ['BITCOIN']
          },
          true
        ),
        (
          {
            '#t': ['otro']
          },
          false
        ),
        (
          {
            '#p': ['c' * 64]
          },
          true
        ),
        (
          {
            '#p': ['e' * 64]
          },
          false
        ),
        ({'#p': <String>[]}, false),
        (
          {
            '#x': ['c' * 64]
          },
          false
        ),
        (
          {
            '#e': ['d' * 64],
            '#t': ['bitcoin']
          },
          true
        ),
        (
          {
            '#e': ['d' * 64],
            '#t': ['otro']
          },
          false
        ),
        (
          {
            '#s': ['solo']
          },
          false
        ),
      ];
      // Dos vueltas sobre el mismo evento: la primera
      // cruza el umbral en el camino, la segunda ya va
      // toda por los conjuntos cacheados.
      for (var vuelta = 0; vuelta < 2; vuelta++) {
        for (final (raw, esperado) in casos) {
          expect(Filter(raw).matches(e), esperado,
              reason: 'vuelta $vuelta, $raw');
        }
      }
    });

    test('valores duplicados se deduplican sin cambiar la semántica', () {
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
          f.matches(evento(tags: [
            ['t', 'tema']
          ])),
          isTrue);
      // Lista vacía sigue vacía (no matchea nada), no desaparece.
      expect(Filter({'ids': <String>[]}).ids, isEmpty);
      expect(Filter({'kinds': <int>[]}).kinds, isEmpty);
    });

    test('SQL: hex64 exacto va por IN, prefijo por rango, >64 nada', () {
      // La condición NIP-40 de expiración va primera en toda
      // variante, con su parámetro (ahora fijo para el test).
      final exactos = filterToSql(
          Filter({
            'ids': ['a' * 64, 'b' * 64, 'a' * 64]
          }),
          nowSeconds: 123);
      expect(exactos.where, contains('events.expiration >= ?'));
      expect(exactos.where, contains('id IN (?, ?)'));
      expect(exactos.params, [123, 'a' * 64, 'b' * 64]);

      final prefijo = filterToSql(
          Filter({
            'authors': ['bb']
          }),
          nowSeconds: 123);
      expect(prefijo.where, contains('pubkey >= ? AND pubkey < ?'));
      expect(prefijo.params, [123, 'bb', 'bc']);

      final mixto = filterToSql(
          Filter({
            'ids': ['a' * 64, 'bb', 'c' * 65]
          }),
          nowSeconds: 123);
      expect(mixto.where, contains('id IN (?)'));
      expect(mixto.where, contains('id >= ? AND id < ?'));
      expect(mixto.params, [123, 'a' * 64, 'bb', 'bc']);

      final imposible = filterToSql(
          Filter({
            'ids': ['c' * 65]
          }),
          nowSeconds: 123);
      expect(imposible.where, contains('AND 0'));
      expect(imposible.params, [123]);
    });

    test('SQL: variantes exactas con search, tags y authors', () {
      // filterToSql reusa los términos ya parseados por el
      // filtro, cachea los placeholders por cantidad y arma
      // las variantes agregando el sufijo LIKE repetido: la
      // salida tiene que ser byte a byte la de antes.
      // Unary `+`: same condition, but that term is not
      // indexable, so no MULTI-INDEX OR over expiration
      // (sql_query.dart, test/expiration_plan_test.dart).
      const expiracion = '(+events.expiration IS NULL OR '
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
          nowSeconds: 123);
      expect(
          q.where,
          '$expiracion AND (pubkey IN (?)) AND kind IN (?, ?) AND '
          'events.created_at >= ? AND id IN (SELECT event_id FROM '
          'event_tags WHERE name = ? AND value IN (?, ?)) AND $like '
          'AND $like AND $like');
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
        r'%\%\_%'
      ]);
      expect(q.whereWithoutSearch,
          q.where.substring(0, q.where.length - ' AND $like'.length * 3));
      expect(q.paramsWithoutSearch, q.params.sublist(0, 8));
      expect(
          q.whereWithoutTags,
          '$expiracion AND (pubkey IN (?)) AND kind IN (?, ?) AND '
          'events.created_at >= ? AND $like AND $like AND $like');
      expect(q.paramsWithoutTags,
          [123, 'b' * 64, 1, 2, 5, '%hola%', '%"mundo"%', r'%\%\_%']);
      expect(
          q.whereWithoutKinds,
          '$expiracion AND (pubkey IN (?)) AND '
          'events.created_at >= ? AND id IN (SELECT event_id FROM '
          'event_tags WHERE name = ? AND value IN (?, ?)) AND $like '
          'AND $like AND $like');
      expect(q.paramsWithoutKinds,
          [123, 'b' * 64, 5, 't', 'x', 'y', '%hola%', '%"mundo"%', r'%\%\_%']);
      expect(q.terms, ['hola', '"mundo"', '%_']);
      expect(q.relevanceParams, q.terms);
      expect(q.matchFts, '"hola" AND """mundo"""');
      expect(q.tagLetters.length, 1);
      expect(q.tagLetters.single.$1, 't');
      expect(q.tagLetters.single.$2, ['x', 'y']);
      expect(q.kindBranches, [1, 2]);
      expect(q.exactAuthors, isTrue);
      const termino = '(length(events.content) - '
          'length(replace(lower(events.content), ?, \'\')))';
      expect(q.relevance, '$termino + $termino + $termino');
      // Sin ids exactos no hay exactAuthors; prefijo vacío no
      // agrega condición; tag vacío anula tagLetters.
      expect(
          filterToSql(
                  Filter({
                    'ids': ['a' * 64],
                    'authors': ['b' * 64]
                  }),
                  nowSeconds: 1)
              .exactAuthors,
          isFalse);
      final vacio = filterToSql(
          Filter({
            'ids': ['']
          }),
          nowSeconds: 1);
      expect(vacio.where, expiracion);
      expect(vacio.params, [1]);
      final tagVacio = filterToSql(
          Filter({
            '#t': <String>[],
            '#p': ['b' * 64]
          }),
          nowSeconds: 1);
      expect(tagVacio.tagLetters, isEmpty);
      expect(tagVacio.where, contains('AND 0 AND'));
    });

    test('search sin importar mayúsculas, todos los términos', () {
      expect(Filter({'search': 'hola mundo'}).matches(evento()), isTrue);
      expect(Filter({'search': 'hola chau'}).matches(evento()), isFalse);
      // Segundo filtro sobre el mismo evento: reusa el cache.
      final e = evento();
      expect(Filter({'search': 'HOLA'}).matches(e), isTrue);
      expect(Filter({'search': 'mundo'}).matches(e), isTrue);
    });

    test('search con índice de n-gramas: misma semántica exacta', () {
      // El índice se arma desde el tercer término distinto sobre
      // el mismo evento; de ahí en más es prefiltro y `contains`
      // confirma. Presente, ausente con n-gramas comunes,
      // términos de 1 y 2 caracteres y unicode tienen que dar
      // lo mismo que escanear.
      final e = evento(content: 'Hola mundo, hola ñandú 🦩 palabra');
      bool busca(String s) => Filter({'search': s}).matches(e);
      expect(busca('chau'), isFalse); // escaneo 1
      expect(busca('hola'), isTrue); // escaneo 2
      // Desde acá manda el índice.
      expect(busca('mundo'), isTrue);
      expect(busca('holamundo'), isFalse); // n-gramas comunes, ausente
      expect(busca('ñandú'), isTrue);
      expect(busca('ñandúx'), isFalse);
      expect(busca('🦩'), isTrue); // par surrogate: término de 2
      expect(busca('x'), isFalse); // término de 1, ausente
      expect(busca('o'), isTrue); // término de 1, presente
      expect(busca('ho'), isTrue); // término de 2, presente
      expect(busca('hz'), isFalse); // término de 2, ausente
      expect(busca('palabra'), isTrue);
      expect(busca('palabras'), isFalse);
      // Muchos términos distintos ausentes: ninguno matchea.
      for (var i = 0; i < 50; i++) {
        expect(busca('ausente$i'), isFalse);
      }
      // Y uno presente después de la ráfaga sigue matcheando.
      expect(busca('mundo palabra'), isTrue);
    });

    test('el mapa crudo no se retiene: mutarlo no cambia el filtro', () {
      // Claves desconocidas y duplicados se descartan al parsear
      // (banco/bench_filtro_crudo.py: retener el crudo dejaba
      // ~2,4 MB de relleno vivo por conexión); el filtro guarda
      // solo los campos parseados, así que tocar el mapa de
      // origen después no lo altera.
      final crudo = <String, dynamic>{
        'kinds': [1],
        'ids': ['a' * 64, 'a' * 64],
        'relleno': 'x' * 12000,
      };
      final filtro = Filter(crudo);
      crudo['kinds'] = [2];
      (crudo['ids'] as List).clear();
      expect(filtro.kinds, [1]);
      expect(filtro.ids, ['a' * 64]);
      expect(filtro.matches(evento()), isTrue);
    });

    test('withoutDuplicates: copias del mismo filtro quedan una', () {
      // banco/bench_filtros_repetidos.py: 10 copias pagaban 10
      // SELECT en el REQ y un OR x10 en el COUNT exacto.
      final base = {
        'kinds': [1, 7],
        'authors': ['b' * 64, 'c' * 64],
        '#t': ['tema', 'otro'],
        'since': 100,
        'limit': 5,
      };
      final reordenado = {
        'kinds': [7, 1, 1],
        'authors': ['c' * 64, 'b' * 64],
        '#t': ['otro', 'tema'],
        'since': 100,
        'limit': 5,
      };
      final distintoLimit = {...base, 'limit': 6};
      final sinKinds = {...base}..remove('kinds');
      final kindsVacios = {...base, 'kinds': <int>[]};
      final unicos = Filter.withoutDuplicates([
        Filter(base),
        Filter(reordenado),
        Filter(distintoLimit),
        Filter(sinKinds),
        Filter(kindsVacios),
        Filter(base),
      ]);
      // Copia y reordenado salen; limit distinto, sin kinds y
      // kinds vacío son filtros distintos (matchean distinto).
      expect(unicos.length, 4);
      expect(unicos.first.limit, 5);
      // search: mayúsculas/espacios no cambian la semántica.
      expect(
          Filter.withoutDuplicates([
            Filter({'search': 'Hola  Mundo'}),
            Filter({'search': 'mundo hola'}),
            Filter({'search': 'hola'}),
          ]).length,
          2);
      // 0/1 filtros: la lista pasa tal cual.
      final uno = [
        Filter({
          'kinds': [1]
        })
      ];
      expect(identical(Filter.withoutDuplicates(uno), uno), isTrue);
      expect(Filter.withoutDuplicates(const []), isEmpty);
    });

    test('sameAs: exactos, prefijos y largos comparan como conjuntos', () {
      // El camino rápido usa los sets de hex64 del parseo;
      // con prefijos o valores >64 mezclados cae a la lista.
      // En todos los casos el orden no importa y un valor
      // distinto (o ausente vs vacío) es otro filtro.
      final exacto = 'a' * 64;
      final otroExacto = 'b' * 64;
      final largo = 'c' * 65;
      expect(
          Filter({
            'authors': [exacto, otroExacto]
          }).sameAs(Filter({
            'authors': [otroExacto, exacto]
          })),
          isTrue);
      expect(
          Filter({
            'authors': [exacto, 'abcd', largo]
          }).sameAs(Filter({
            'authors': [largo, exacto, 'abcd']
          })),
          isTrue);
      expect(
          Filter({
            'authors': [exacto, 'abcd']
          }).sameAs(Filter({
            'authors': [exacto, 'abce']
          })),
          isFalse);
      expect(
          Filter({
            'ids': [largo]
          }).sameAs(Filter({
            'ids': ['c' * 64]
          })),
          isFalse);
      expect(Filter({'authors': <String>[]}).sameAs(Filter({})), isFalse);
      expect(
          Filter({
            'authors': ['abcd', 'efgh']
          }).sameAs(Filter({
            'authors': ['efgh', 'abcd']
          })),
          isTrue);
    });

    test('parseo en una pasada: mismos campos que la referencia', () {
      // Referencia: el parseo anterior (map/toSet/toList por
      // campo, #t deduplicado dos veces). El nuevo construye
      // lista e índice juntos; los campos observables y el
      // matches tienen que ser idénticos, también con
      // valores no-string (toString), prefijos y largos
      // repetidos más allá del umbral del set auxiliar,
      // kinds/since double y #x en null.
      List<String>? listaRef(Map<String, dynamic> raw, String clave) =>
          (raw[clave] as List?)?.map((e) => e.toString()).toSet().toList();
      Map<String, List<String>> tagsRef(Map<String, dynamic> raw) => {
            for (final entrada in raw.entries)
              if (entrada.key.startsWith('#') && entrada.key.length == 2)
                entrada.key[1]: entrada.key == '#t'
                    ? (listaRef(raw, entrada.key) ?? const [])
                        .map((v) => v.toLowerCase())
                        .toSet()
                        .toList()
                    : listaRef(raw, entrada.key) ?? const [],
          };
      final crudos = <Map<String, dynamic>>[
        {},
        {
          'kinds': [1, 1.0, 7.9, 1],
          'limit': 20.0,
          'since': 100.5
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
      for (final crudo in crudos) {
        final f = Filter(crudo);
        expect(f.ids, listaRef(crudo, 'ids'), reason: '$crudo');
        expect(f.authors, listaRef(crudo, 'authors'), reason: '$crudo');
        expect(
            f.kinds,
            (crudo['kinds'] as List?)
                ?.map((k) => (k as num).toInt())
                .toSet()
                .toList(),
            reason: '$crudo');
        expect(f.since, (crudo['since'] as num?)?.toInt());
        expect(f.limit, (crudo['limit'] as num?)?.toInt());
        expect(f.tagFilters, tagsRef(crudo), reason: '$crudo');
      }
      // Malformados: tira en el mismo campo que antes (ids
      // antes que kinds, kinds antes que #x).
      expect(() => Filter({'ids': 'no-lista', 'kinds': 'no-lista'}),
          throwsA(isA<TypeError>()));
      expect(
          () => Filter({
                'kinds': ['uno'],
                '#p': 'no-lista'
              }),
          throwsA(isA<TypeError>()));
      expect(() => Filter({'since': 'ayer'}), throwsA(isA<TypeError>()));
      expect(() => Filter({'search': 42}), throwsA(isA<TypeError>()));
    });

    test('search con índice: contenido más corto que el término', () {
      final e = evento(content: 'ab');
      bool busca(String s) => Filter({'search': s}).matches(e);
      expect(busca('a'), isTrue);
      expect(busca('b'), isTrue);
      expect(busca('abc'), isFalse);
      expect(busca('ab'), isTrue);
      expect(busca('ba'), isFalse);
      expect(busca(''), isTrue); // sin términos: no filtra
    });
  });
}
