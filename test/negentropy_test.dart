/// Test del núcleo Negentropy V1 (NIP-77): vectores compartidos con
/// el espejo Python (banco/negentropy_proto.py), errores de parseo y
/// convergencia ida y vuelta entre dos instancias, con have/need
/// exactos de ambos lados.
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/negentropy.dart';
import 'package:test/test.dart';

Uint8List idByte(int b) => Uint8List.fromList(List.filled(32, b));

Uint8List idSemilla(int semilla) =>
    Uint8List.fromList(sha256.convert('id-$semilla'.codeUnits).bytes);

RegistroNegentropy reg(int ts, Uint8List id) => RegistroNegentropy(ts, id);

/// Conversación completa A (inicia) <-> B. Devuelve have/need de
/// ambos y la cantidad de rondas; falla si no converge.
({
  List<String> haveA,
  List<String> needA,
  List<String> haveB,
  List<String> needB,
  int rondas
}) conversar(Negentropy a, Negentropy b) {
  final haveA = <String>[], needA = <String>[];
  final haveB = <String>[], needB = <String>[];
  var msg = a.initiate();
  for (var ronda = 1; ronda <= 100; ronda++) {
    final rb = b.reconcile(msg);
    haveB.addAll(rb.have.map(bytesToHex));
    needB.addAll(rb.need.map(bytesToHex));
    if (rb.respuesta == null) {
      return (
        haveA: haveA,
        needA: needA,
        haveB: haveB,
        needB: needB,
        rondas: ronda
      );
    }
    final ra = a.reconcile(rb.respuesta!);
    haveA.addAll(ra.have.map(bytesToHex));
    needA.addAll(ra.need.map(bytesToHex));
    if (ra.respuesta == null) {
      return (
        haveA: haveA,
        needA: needA,
        haveB: haveB,
        needB: needB,
        rondas: ronda
      );
    }
    msg = ra.respuesta!;
  }
  fail('no convergió en 100 rondas');
}

void main() {
  group('vectores (mismos que banco/negentropy_proto.py)', () {
    test('varint base128 MSB primero', () {
      expect(bytesToHex(codificarVarintNegentropy(0)), '00');
      expect(bytesToHex(codificarVarintNegentropy(127)), '7f');
      expect(bytesToHex(codificarVarintNegentropy(128)), '8100');
      expect(bytesToHex(codificarVarintNegentropy(300)), '822c');
      expect(bytesToHex(codificarVarintNegentropy(16384)), '818000');
    });

    test('fingerprint', () {
      expect(
          bytesToHex(huellaNegentropy([])), '7f9c9e31ac8256ca2f258583df262dbc');
      expect(bytesToHex(huellaNegentropy([idByte(0)])),
          '1fd4247443c9440cb3c48c2885193719');
      expect(
          bytesToHex(huellaNegentropy([
            Uint8List.fromList([1, ...List.filled(31, 0)])
          ])),
          '2e255099d6d6bee307c8e7075acc78f9');
      // Carry entre limbs y desborde mód 2^256 (suma en limbs de
      // 32 bits, no BigInt): 0xff..ff + 0xff..ff y 0xff..ff + 1.
      expect(bytesToHex(huellaNegentropy([idByte(0xff), idByte(0xff)])),
          'c66ec0b91041dd7d6987a5478d39fdb0');
      expect(
          bytesToHex(huellaNegentropy([
            idByte(0xff),
            Uint8List.fromList([1, ...List.filled(31, 0)])
          ])),
          '58cc2f44d3a27866874701fbad573da9');
      // Carry del primer limb al segundo.
      expect(
          bytesToHex(huellaNegentropy([
            Uint8List.fromList([0xff, 0xff, 0xff, 0xff, ...List.filled(28, 0)]),
            Uint8List.fromList([1, ...List.filled(31, 0)])
          ])),
          'ddf955cbed76e6c89ac79ff572938d88');
    });

    test('mensaje inicial idéntico al espejo Python', () {
      expect(bytesToHex(Negentropy([]).initiate()),
          '610000017f9c9e31ac8256ca2f258583df262dbc');
      final fijo = [
        reg(1000, idByte(0x11)),
        reg(1000, idByte(0x22)),
        reg(2000, idByte(0x33)),
      ];
      expect(bytesToHex(Negentropy(fijo).initiate()),
          '61000001269c730e8b5034c65f0d6f4ce45e4287');
      // El orden de entrada no importa: se ordena adentro.
      expect(bytesToHex(Negentropy(fijo.reversed).initiate()),
          '61000001269c730e8b5034c65f0d6f4ce45e4287');
    });

    test('huella de subrango por sumas prefijo = huella directa', () {
      // La huella interna de un rango sale de restar sumas
      // prefijo (O(1), ver negentropy.dart): tiene que dar igual
      // que huellaNegentropy de esos ids, también con desborde
      // mód 2^256 y borrow entre limbs (0xff..ff + 1) y con el
      // rango empezando después del primer registro.
      final uno = Uint8List.fromList([1, ...List.filled(31, 0)]);
      final neg = Negentropy([
        reg(1, idByte(0xff)),
        reg(2, idByte(0xff)),
        reg(3, uno),
        reg(5, idByte(0x11)),
      ]);
      // Skip hasta ts=2, fingerprint de [2,4) = {0xff..ff, 1},
      // Skip hasta infinito: si la huella coincide, todo Skip.
      final mensaje = [
        0x61, 0x03, 0x00, 0x00, // bound ts=2, modo Skip
        0x03, 0x00, 0x01, // bound ts=4, modo Fingerprint
        ...huellaNegentropy([idByte(0xff), uno]),
        0x00, 0x00, 0x00, // bound infinito, modo Skip
      ];
      final r = neg.reconcile(mensaje);
      expect(bytesToHex(r.respuesta!), '61030000030000000000');
      expect(r.have, isEmpty);
      expect(r.need, isEmpty);
    });
  });

  group('parseo y límites', () {
    test('versión distinta devuelve [0x61]', () {
      final r = Negentropy([]).reconcile([0x62, 0x00, 0x00, 0x00]);
      expect(r.respuesta, [0x61]);
      expect(r.have, isEmpty);
      expect(r.need, isEmpty);
    });

    test('sin bound infinito: Skip implícito (NIP-77)', () {
      // Rango Skip hasta ts=1 y nada más: el resto es Skip implícito.
      final r = Negentropy([]).reconcile([0x61, 0x02, 0x00, 0x00]);
      expect(r.respuesta, isNull);
      expect(r.have, isEmpty);
    });

    test('[0x61] solo: nada que contestar', () {
      expect(Negentropy([]).reconcile([0x61]).respuesta, isNull);
    });

    test('truncados y modo inválido: FormatException', () {
      final casos = <List<int>>[
        [], // vacío
        [0x61, 0x00, 0x00, 0x01, 0x00], // fingerprint truncado
        [0x61, 0x00, 0x00, 0x07], // modo inválido
        [0x61, 0x81], // varint truncado
        [0x61, 0x00, 0x00, 0x02, 0x01, 0xaa], // idlist truncado
        [0x61, 0x00, 0x21, 0x00], // prefijo > 32
        // bound infinito y después otro rango
        [0x61, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
        // bounds fuera de orden: ts 10 y después prefijo menor a igual ts
        [
          0x61,
          0x0b,
          0x01,
          0x80,
          0x00,
          0x01,
          0x01,
          0x10,
          0x00,
          0x00,
          0x00,
          0x00
        ],
      ];
      for (final malo in casos) {
        expect(() => Negentropy([]).reconcile(malo), throwsFormatException,
            reason: bytesToHex(malo));
      }
    });

    test('validación de registros y factory hex', () {
      expect(() => Negentropy([reg(-1, idByte(1))]), throwsArgumentError);
      expect(() => Negentropy([reg(0, Uint8List(31))]), throwsArgumentError);
      expect(() => RegistroNegentropy.hex(0, 'abcd'), throwsArgumentError);
      final r = RegistroNegentropy.hex(5, 'ab' * 32);
      expect(r.timestamp, 5);
      expect(bytesToHex(r.id), 'ab' * 32);
      // Duplicados exactos se descartan, vengan ordenados o no;
      // mismo id con otro timestamp es otro registro.
      expect(Negentropy([reg(1, idByte(1)), reg(1, idByte(1))]).recordCount, 1);
      expect(
          Negentropy([
            reg(2, idByte(2)),
            reg(1, idByte(1)),
            reg(2, idByte(2)),
            reg(3, idByte(1)),
          ]).recordCount,
          3);
    });
  });

  group('convergencia', () {
    test('conjuntos iguales: Skip y termina sin have/need', () {
      final fijo = [
        reg(1000, idByte(0x11)),
        reg(1000, idByte(0x22)),
        reg(2000, idByte(0x33)),
      ];
      final a = Negentropy(fijo), b = Negentropy(fijo);
      final rb = b.reconcile(a.initiate());
      expect(bytesToHex(rb.respuesta!), '61000000'); // rango inf, Skip
      final ra = a.reconcile(rb.respuesta!);
      expect(ra.respuesta, isNull);
      expect(ra.have, isEmpty);
      expect(ra.need, isEmpty);
    });

    test('difieren poco: ambos aprenden have/need exactos', () {
      final a = Negentropy(
          [reg(100, idByte(1)), reg(200, idByte(2)), reg(300, idByte(3))]);
      final b = Negentropy(
          [reg(100, idByte(1)), reg(200, idByte(9)), reg(400, idByte(4))]);
      final r = conversar(a, b);
      expect(r.haveA.toSet(), {bytesToHex(idByte(2)), bytesToHex(idByte(3))});
      expect(r.needA.toSet(), {bytesToHex(idByte(4)), bytesToHex(idByte(9))});
      expect(r.haveB.toSet(), r.needA.toSet());
      expect(r.needB.toSet(), r.haveA.toSet());
    });

    test('aleatorio grande con solape y timestamps repetidos', () {
      final rng = Random(42);
      final universo = [
        for (var i = 0; i < 600; i++)
          reg([1000, 1000, 2000, 3000, 5000][rng.nextInt(5)], idSemilla(i))
      ];
      final setA = [
        for (final r in universo)
          if (rng.nextDouble() < 0.7) r
      ];
      final setB = [
        for (final r in universo)
          if (rng.nextDouble() < 0.7) r
      ];
      final idsA = setA.map((r) => bytesToHex(r.id)).toSet();
      final idsB = setB.map((r) => bytesToHex(r.id)).toSet();
      final r = conversar(Negentropy(setA), Negentropy(setB));
      expect(r.haveA.toSet(), idsA.difference(idsB));
      expect(r.needA.toSet(), idsB.difference(idsA));
      expect(r.haveB.toSet(), idsB.difference(idsA));
      expect(r.needB.toSet(), idsA.difference(idsB));
      // Sin duplicados en lo aprendido.
      expect(r.haveA.length, r.haveA.toSet().length);
      expect(r.needA.length, r.needA.toSet().length);
      expect(r.rondas, lessThan(20));
    });

    test('todos con el mismo timestamp: bounds por prefijo de id', () {
      final universo = [for (var i = 0; i < 500; i++) reg(777, idSemilla(i))];
      final setA = universo.where((r) => r.id[0] % 3 != 0).toList();
      final setB = universo.where((r) => r.id[0] % 4 != 0).toList();
      final idsA = setA.map((r) => bytesToHex(r.id)).toSet();
      final idsB = setB.map((r) => bytesToHex(r.id)).toSet();
      final r = conversar(Negentropy(setA), Negentropy(setB));
      expect(r.haveA.toSet(), idsA.difference(idsB));
      expect(r.needA.toSet(), idsB.difference(idsA));
      expect(r.haveB.toSet(), idsB.difference(idsA));
      expect(r.needB.toSet(), idsA.difference(idsB));
    });

    test('vacío contra muchos, en ambos sentidos', () {
      final muchos = [
        for (var i = 0; i < 300; i++) reg(1000 + i, idSemilla(i))
      ];
      final ids = muchos.map((r) => bytesToHex(r.id)).toSet();

      var r = conversar(Negentropy([]), Negentropy(muchos));
      expect(r.needA.toSet(), ids);
      expect(r.haveB.toSet(), ids);
      expect(r.haveA, isEmpty);
      expect(r.needB, isEmpty);

      r = conversar(Negentropy(muchos), Negentropy([]));
      expect(r.haveA.toSet(), ids);
      expect(r.needB.toSet(), ids);
      expect(r.needA, isEmpty);
      expect(r.haveB, isEmpty);
    });

    test('IdList con prefijo compartido, duplicados y orden', () {
      // Mismos primeros 8 bytes: la cubeta por clave junta
      // candidatos y la igualdad se confirma byte a byte.
      Uint8List conPrefijo(int resto) =>
          Uint8List.fromList([...List.filled(8, 1), ...List.filled(24, resto)]);
      final a = conPrefijo(2), b = conPrefijo(3), c = conPrefijo(4);
      Uint8List idList(List<Uint8List> ids) => Uint8List.fromList([
            0x61, 0, 0, 2, ids.length, // bound infinito, IdList
            for (final id in ids) ...id,
          ]);
      // Propio a duplicado con otro timestamp: have lo trae
      // por registro si falta, y no rompe la igualdad de sets.
      final neg = Negentropy([reg(100, a), reg(101, a), reg(102, b)]);
      final r = neg.reconcile(idList([b, b, c, a]));
      expect(r.have, isEmpty);
      expect(r.need.map(bytesToHex), [bytesToHex(c)]);

      final iguales = Negentropy([reg(100, a), reg(101, a), reg(102, b)])
          .reconcile(idList([b, a]));
      expect(iguales.have, isEmpty);
      expect(iguales.need, isEmpty);
      expect(iguales.respuesta, [0x61, 0, 0, 0]); // Skip
    });

    test('disjuntos grandes', () {
      final setA = [for (var i = 0; i < 400; i++) reg(1000 + i, idSemilla(i))];
      final setB = [
        for (var i = 400; i < 800; i++) reg(1000 + i, idSemilla(i))
      ];
      final r = conversar(Negentropy(setA), Negentropy(setB));
      expect(r.haveA.toSet(), setA.map((e) => bytesToHex(e.id)).toSet());
      expect(r.needA.toSet(), setB.map((e) => bytesToHex(e.id)).toSet());
      expect(r.rondas, lessThan(20));
    });
  });
}
