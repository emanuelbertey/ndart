/// Filtro.coincide con valores indexados en sets: la semántica
/// tiene que ser la misma que escanear las listas (prefijos en
/// ids/authors, kinds, tags #x, search NIP-50), también en los
/// bordes: lista vacía no matchea nada, valor de más de 64 nunca
/// es prefijo de un hex64 y prefijo vacío matchea todo.
library;

import 'package:ndart/busqueda.dart';
import 'package:ndart/consulta_sql.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/filtro.dart';
import 'package:test/test.dart';

Evento evento(
        {List<List<String>> tags = const [], String content = 'Hola Mundo'}) =>
    Evento(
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
          Filtro({
            'ids': ['a' * 64]
          }).coincide(evento()),
          isTrue);
      expect(
          Filtro({
            'ids': ['c' * 64]
          }).coincide(evento()),
          isFalse);
      expect(
          Filtro({
            'authors': ['b' * 64]
          }).coincide(evento()),
          isTrue);
      expect(
          Filtro({
            'authors': ['a' * 64]
          }).coincide(evento()),
          isFalse);
    });

    test('prefijo corto sigue matcheando como prefijo', () {
      expect(
          Filtro({
            'ids': ['aaa']
          }).coincide(evento()),
          isTrue);
      expect(
          Filtro({
            'ids': ['aab']
          }).coincide(evento()),
          isFalse);
      expect(
          Filtro({
            'authors': ['bb', 'cc']
          }).coincide(evento()),
          isTrue);
    });

    test('prefijo vacío matchea todo y lista vacía nada', () {
      expect(
          Filtro({
            'ids': ['']
          }).coincide(evento()),
          isTrue);
      expect(Filtro({'ids': <String>[]}).coincide(evento()), isFalse);
      expect(Filtro({'authors': <String>[]}).coincide(evento()), isFalse);
    });

    test('valor de más de 64 nunca matchea', () {
      expect(
          Filtro({
            'ids': ['a' * 65]
          }).coincide(evento()),
          isFalse);
    });

    test('mezcla de exactos y prefijos entre 1.000 valores', () {
      final muchos = [
        for (var i = 0; i < 999; i++) i.toRadixString(16).padLeft(64, '0'),
        'b' * 64,
      ];
      expect(Filtro({'authors': muchos}).coincide(evento()), isTrue);
      expect(Filtro({'authors': muchos.sublist(0, 999)}).coincide(evento()),
          isFalse);
    });
  });

  group('kinds, since/until, tags y search', () {
    test('kinds vacío no matchea, presente sí', () {
      expect(Filtro({'kinds': <int>[]}).coincide(evento()), isFalse);
      expect(
          Filtro({
            'kinds': [7, 1]
          }).coincide(evento()),
          isTrue);
      expect(
          Filtro({
            'kinds': [7]
          }).coincide(evento()),
          isFalse);
    });

    test('since/until inclusivos', () {
      expect(Filtro({'since': 1700000000}).coincide(evento()), isTrue);
      expect(Filtro({'until': 1700000000}).coincide(evento()), isTrue);
      expect(Filtro({'since': 1700000001}).coincide(evento()), isFalse);
    });

    test('tag #x contra cualquier valor del evento', () {
      final e = evento(tags: [
        ['p', 'c' * 64],
        ['p', 'd' * 64],
        ['t', 'tema'],
        ['solo'],
      ]);
      expect(
          Filtro({
            '#p': ['d' * 64]
          }).coincide(e),
          isTrue);
      expect(
          Filtro({
            '#p': ['e' * 64]
          }).coincide(e),
          isFalse);
      expect(
          Filtro({
            '#t': ['tema'],
            '#p': ['c' * 64]
          }).coincide(e),
          isTrue);
      expect(
          Filtro({
            '#t': ['otro']
          }).coincide(e),
          isFalse);
      expect(Filtro({'#p': <String>[]}).coincide(e), isFalse);
    });

    test('valores duplicados se deduplican sin cambiar la semántica', () {
      final f = Filtro({
        'ids': ['a' * 64, 'a' * 64, 'c' * 64, 'a' * 64],
        'authors': ['b' * 64, 'b' * 64],
        'kinds': [1, 1, 7, 1],
        '#t': ['tema', 'tema', 'otro'],
        'search': 'hola hola mundo hola',
      });
      expect(f.ids, ['a' * 64, 'c' * 64]);
      expect(f.authors, ['b' * 64]);
      expect(f.kinds, [1, 7]);
      expect(f.tagsFiltro['t'], ['tema', 'otro']);
      expect(f.terminos, ['hola', 'mundo']);
      expect(terminosBusqueda('Nota nota NOTA'), ['nota']);
      expect(
          f.coincide(evento(tags: [
            ['t', 'tema']
          ])),
          isTrue);
      // Lista vacía sigue vacía (no matchea nada), no desaparece.
      expect(Filtro({'ids': <String>[]}).ids, isEmpty);
      expect(Filtro({'kinds': <int>[]}).kinds, isEmpty);
    });

    test('SQL: hex64 exacto va por IN, prefijo por rango, >64 nada', () {
      // La condición NIP-40 de expiración va primera en toda
      // variante, con su parámetro (ahora fijo para el test).
      final exactos = filtroASql(
          Filtro({
            'ids': ['a' * 64, 'b' * 64, 'a' * 64]
          }),
          ahoraSegundos: 123);
      expect(exactos.where, contains('events.expiration >= ?'));
      expect(exactos.where, contains('id IN (?, ?)'));
      expect(exactos.params, [123, 'a' * 64, 'b' * 64]);

      final prefijo = filtroASql(
          Filtro({
            'authors': ['bb']
          }),
          ahoraSegundos: 123);
      expect(prefijo.where, contains('pubkey >= ? AND pubkey < ?'));
      expect(prefijo.params, [123, 'bb', 'bc']);

      final mixto = filtroASql(
          Filtro({
            'ids': ['a' * 64, 'bb', 'c' * 65]
          }),
          ahoraSegundos: 123);
      expect(mixto.where, contains('id IN (?)'));
      expect(mixto.where, contains('id >= ? AND id < ?'));
      expect(mixto.params, [123, 'a' * 64, 'bb', 'bc']);

      final imposible = filtroASql(
          Filtro({
            'ids': ['c' * 65]
          }),
          ahoraSegundos: 123);
      expect(imposible.where, contains('AND 0'));
      expect(imposible.params, [123]);
    });

    test('search sin importar mayúsculas, todos los términos', () {
      expect(Filtro({'search': 'hola mundo'}).coincide(evento()), isTrue);
      expect(Filtro({'search': 'hola chau'}).coincide(evento()), isFalse);
      // Segundo filtro sobre el mismo evento: reusa el cache.
      final e = evento();
      expect(Filtro({'search': 'HOLA'}).coincide(e), isTrue);
      expect(Filtro({'search': 'mundo'}).coincide(e), isTrue);
    });

    test('search con índice de n-gramas: misma semántica exacta', () {
      // El índice se arma desde el tercer término distinto sobre
      // el mismo evento; de ahí en más es prefiltro y `contains`
      // confirma. Presente, ausente con n-gramas comunes,
      // términos de 1 y 2 caracteres y unicode tienen que dar
      // lo mismo que escanear.
      final e = evento(content: 'Hola mundo, hola ñandú 🦩 palabra');
      bool busca(String s) => Filtro({'search': s}).coincide(e);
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
      final filtro = Filtro(crudo);
      crudo['kinds'] = [2];
      (crudo['ids'] as List).clear();
      expect(filtro.kinds, [1]);
      expect(filtro.ids, ['a' * 64]);
      expect(filtro.coincide(evento()), isTrue);
    });

    test('sinRepetidos: copias del mismo filtro quedan una', () {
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
      final unicos = Filtro.sinRepetidos([
        Filtro(base),
        Filtro(reordenado),
        Filtro(distintoLimit),
        Filtro(sinKinds),
        Filtro(kindsVacios),
        Filtro(base),
      ]);
      // Copia y reordenado salen; limit distinto, sin kinds y
      // kinds vacío son filtros distintos (matchean distinto).
      expect(unicos.length, 4);
      expect(unicos.first.limit, 5);
      // search: mayúsculas/espacios no cambian la semántica.
      expect(
          Filtro.sinRepetidos([
            Filtro({'search': 'Hola  Mundo'}),
            Filtro({'search': 'mundo hola'}),
            Filtro({'search': 'hola'}),
          ]).length,
          2);
      // 0/1 filtros: la lista pasa tal cual.
      final uno = [
        Filtro({
          'kinds': [1]
        })
      ];
      expect(identical(Filtro.sinRepetidos(uno), uno), isTrue);
      expect(Filtro.sinRepetidos(const []), isEmpty);
    });

    test('search con índice: contenido más corto que el término', () {
      final e = evento(content: 'ab');
      bool busca(String s) => Filtro({'search': s}).coincide(e);
      expect(busca('a'), isTrue);
      expect(busca('b'), isTrue);
      expect(busca('abc'), isFalse);
      expect(busca('ab'), isTrue);
      expect(busca('ba'), isFalse);
      expect(busca(''), isTrue); // sin términos: no filtra
    });
  });
}
