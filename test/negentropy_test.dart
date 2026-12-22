// Test of the Negentropy V1 core (NIP-77): vectors shared with
// the Python mirror (banco/negentropy_proto.py), parse errors and
// round-trip convergence between two instances, with exact have/need
// on both sides.
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/negentropy.dart';
import 'package:test/test.dart';

Uint8List idByte(int b) => Uint8List.fromList(List.filled(32, b));

Uint8List idSeed(int seed) =>
    Uint8List.fromList(sha256.convert('id-$seed'.codeUnits).bytes);

NegentropyRecord reg(int ts, Uint8List id) => NegentropyRecord(ts, id);

/// Full conversation A (initiates) <-> B. Returns have/need of
/// both and the round count; fails if it does not converge.
({
  List<String> haveA,
  List<String> needA,
  List<String> haveB,
  List<String> needB,
  int rounds,
})
chat(Negentropy a, Negentropy b) {
  final haveA = <String>[], needA = <String>[];
  final haveB = <String>[], needB = <String>[];
  var msg = a.initiate();
  for (var round = 1; round <= 100; round++) {
    final rb = b.reconcile(msg);
    haveB.addAll(rb.have.map(bytesToHex));
    needB.addAll(rb.need.map(bytesToHex));
    if (rb.reply == null) {
      return (
        haveA: haveA,
        needA: needA,
        haveB: haveB,
        needB: needB,
        rounds: round,
      );
    }
    final ra = a.reconcile(rb.reply!);
    haveA.addAll(ra.have.map(bytesToHex));
    needA.addAll(ra.need.map(bytesToHex));
    if (ra.reply == null) {
      return (
        haveA: haveA,
        needA: needA,
        haveB: haveB,
        needB: needB,
        rounds: round,
      );
    }
    msg = ra.reply!;
  }
  fail('did not converge in 100 rounds');
}

void main() {
  group('vectors (same as banco/negentropy_proto.py)', () {
    test('base128 varint MSB first', () {
      expect(bytesToHex(encodeVarintNegentropy(0)), '00');
      expect(bytesToHex(encodeVarintNegentropy(127)), '7f');
      expect(bytesToHex(encodeVarintNegentropy(128)), '8100');
      expect(bytesToHex(encodeVarintNegentropy(300)), '822c');
      expect(bytesToHex(encodeVarintNegentropy(16384)), '818000');
    });

    test('fingerprint', () {
      expect(
        bytesToHex(fingerprintNegentropy([])),
        '7f9c9e31ac8256ca2f258583df262dbc',
      );
      expect(
        bytesToHex(fingerprintNegentropy([idByte(0)])),
        '1fd4247443c9440cb3c48c2885193719',
      );
      expect(
        bytesToHex(
          fingerprintNegentropy([
            Uint8List.fromList([1, ...List.filled(31, 0)]),
          ]),
        ),
        '2e255099d6d6bee307c8e7075acc78f9',
      );
      // Carry between limbs and overflow mod 2^256 (addition in 32-bit
      // limbs, no BigInt): 0xff..ff + 0xff..ff and 0xff..ff + 1.
      expect(
        bytesToHex(fingerprintNegentropy([idByte(0xff), idByte(0xff)])),
        'c66ec0b91041dd7d6987a5478d39fdb0',
      );
      expect(
        bytesToHex(
          fingerprintNegentropy([
            idByte(0xff),
            Uint8List.fromList([1, ...List.filled(31, 0)]),
          ]),
        ),
        '58cc2f44d3a27866874701fbad573da9',
      );
      // Carry from the first limb to the second.
      expect(
        bytesToHex(
          fingerprintNegentropy([
            Uint8List.fromList([0xff, 0xff, 0xff, 0xff, ...List.filled(28, 0)]),
            Uint8List.fromList([1, ...List.filled(31, 0)]),
          ]),
        ),
        'ddf955cbed76e6c89ac79ff572938d88',
      );
    });

    test('initial message identical to the Python mirror', () {
      expect(
        bytesToHex(Negentropy([]).initiate()),
        '610000017f9c9e31ac8256ca2f258583df262dbc',
      );
      final fixed = [
        reg(1000, idByte(0x11)),
        reg(1000, idByte(0x22)),
        reg(2000, idByte(0x33)),
      ];
      expect(
        bytesToHex(Negentropy(fixed).initiate()),
        '61000001269c730e8b5034c65f0d6f4ce45e4287',
      );
      // Input order does not matter: sorted inside.
      expect(
        bytesToHex(Negentropy(fixed.reversed).initiate()),
        '61000001269c730e8b5034c65f0d6f4ce45e4287',
      );
    });

    test('subrange fingerprint by prefix sums = direct fingerprint', () {
      // The inner fingerprint of a range comes from subtracting prefix
      // sums (O(1), see negentropy.dart): must equal
      // fingerprintNegentropy of those ids, also with overflow
      // mod 2^256 and borrow between limbs (0xff..ff + 1) and with the
      // range starting after the first record.
      final one = Uint8List.fromList([1, ...List.filled(31, 0)]);
      final neg = Negentropy([
        reg(1, idByte(0xff)),
        reg(2, idByte(0xff)),
        reg(3, one),
        reg(5, idByte(0x11)),
      ]);
      // Skip until ts=2, fingerprint of [2,4) = {0xff..ff, 1},
      // Skip until infinity: if the fingerprint matches, all Skip.
      final message = [
        0x61, 0x03, 0x00, 0x00, // bound ts=2, Skip mode
        0x03, 0x00, 0x01, // bound ts=4, Fingerprint mode
        ...fingerprintNegentropy([idByte(0xff), one]),
        0x00, 0x00, 0x00, // infinite bound, Skip mode
      ];
      final r = neg.reconcile(message);
      expect(bytesToHex(r.reply!), '61030000030000000000');
      expect(r.have, isEmpty);
      expect(r.need, isEmpty);
    });
  });

  group('parsing and limits', () {
    test('different version returns [0x61]', () {
      final r = Negentropy([]).reconcile([0x62, 0x00, 0x00, 0x00]);
      expect(r.reply, [0x61]);
      expect(r.have, isEmpty);
      expect(r.need, isEmpty);
    });

    test('without infinite bound: implicit Skip (NIP-77)', () {
      // Skip range until ts=1 and nothing else: the rest is implicit Skip.
      final r = Negentropy([]).reconcile([0x61, 0x02, 0x00, 0x00]);
      expect(r.reply, isNull);
      expect(r.have, isEmpty);
    });

    test('[0x61] alone: nothing to answer', () {
      expect(Negentropy([]).reconcile([0x61]).reply, isNull);
    });

    test('truncated and invalid mode: FormatException', () {
      final testCases = <List<int>>[
        [], // empty
        [0x61, 0x00, 0x00, 0x01, 0x00], // truncated fingerprint
        [0x61, 0x00, 0x00, 0x07], // invalid mode
        [0x61, 0x81], // truncated varint
        [0x61, 0x00, 0x00, 0x02, 0x01, 0xaa], // truncated idlist
        [0x61, 0x00, 0x21, 0x00], // prefix > 32
        // infinite bound and then another range
        [0x61, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
        // bounds out of order: ts 10 and then smaller prefix at same ts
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
          0x00,
        ],
      ];
      for (final bad in testCases) {
        expect(
          () => Negentropy([]).reconcile(bad),
          throwsFormatException,
          reason: bytesToHex(bad),
        );
      }
    });

    test('record validation and hex factory', () {
      expect(() => Negentropy([reg(-1, idByte(1))]), throwsArgumentError);
      expect(() => Negentropy([reg(0, Uint8List(31))]), throwsArgumentError);
      expect(() => NegentropyRecord.hex(0, 'abcd'), throwsArgumentError);
      final r = NegentropyRecord.hex(5, 'ab' * 32);
      expect(r.timestamp, 5);
      expect(bytesToHex(r.id), 'ab' * 32);
      // Exact duplicates are dropped, sorted or not;
      // same id with another timestamp is another record.
      expect(Negentropy([reg(1, idByte(1)), reg(1, idByte(1))]).recordCount, 1);
      expect(
        Negentropy([
          reg(2, idByte(2)),
          reg(1, idByte(1)),
          reg(2, idByte(2)),
          reg(3, idByte(1)),
        ]).recordCount,
        3,
      );
    });
  });

  group('convergence', () {
    test('equal sets: Skip and ends without have/need', () {
      final fixed = [
        reg(1000, idByte(0x11)),
        reg(1000, idByte(0x22)),
        reg(2000, idByte(0x33)),
      ];
      final a = Negentropy(fixed), b = Negentropy(fixed);
      final rb = b.reconcile(a.initiate());
      expect(bytesToHex(rb.reply!), '61000000'); // inf range, Skip
      final ra = a.reconcile(rb.reply!);
      expect(ra.reply, isNull);
      expect(ra.have, isEmpty);
      expect(ra.need, isEmpty);
    });

    test('differ little: both learn exact have/need', () {
      final a = Negentropy([
        reg(100, idByte(1)),
        reg(200, idByte(2)),
        reg(300, idByte(3)),
      ]);
      final b = Negentropy([
        reg(100, idByte(1)),
        reg(200, idByte(9)),
        reg(400, idByte(4)),
      ]);
      final r = chat(a, b);
      expect(r.haveA.toSet(), {bytesToHex(idByte(2)), bytesToHex(idByte(3))});
      expect(r.needA.toSet(), {bytesToHex(idByte(4)), bytesToHex(idByte(9))});
      expect(r.haveB.toSet(), r.needA.toSet());
      expect(r.needB.toSet(), r.haveA.toSet());
    });

    test('large random with overlap and repeated timestamps', () {
      final rng = Random(42);
      final universe = [
        for (var i = 0; i < 600; i++)
          reg([1000, 1000, 2000, 3000, 5000][rng.nextInt(5)], idSeed(i)),
      ];
      final setA = [
        for (final r in universe)
          if (rng.nextDouble() < 0.7) r,
      ];
      final setB = [
        for (final r in universe)
          if (rng.nextDouble() < 0.7) r,
      ];
      final idsA = setA.map((r) => bytesToHex(r.id)).toSet();
      final idsB = setB.map((r) => bytesToHex(r.id)).toSet();
      final r = chat(Negentropy(setA), Negentropy(setB));
      expect(r.haveA.toSet(), idsA.difference(idsB));
      expect(r.needA.toSet(), idsB.difference(idsA));
      expect(r.haveB.toSet(), idsB.difference(idsA));
      expect(r.needB.toSet(), idsA.difference(idsB));
      // No duplicates in what was learned.
      expect(r.haveA.length, r.haveA.toSet().length);
      expect(r.needA.length, r.needA.toSet().length);
      expect(r.rounds, lessThan(20));
    });

    test('all with the same timestamp: bounds by id prefix', () {
      final universe = [for (var i = 0; i < 500; i++) reg(777, idSeed(i))];
      final setA = universe.where((r) => r.id[0] % 3 != 0).toList();
      final setB = universe.where((r) => r.id[0] % 4 != 0).toList();
      final idsA = setA.map((r) => bytesToHex(r.id)).toSet();
      final idsB = setB.map((r) => bytesToHex(r.id)).toSet();
      final r = chat(Negentropy(setA), Negentropy(setB));
      expect(r.haveA.toSet(), idsA.difference(idsB));
      expect(r.needA.toSet(), idsB.difference(idsA));
      expect(r.haveB.toSet(), idsB.difference(idsA));
      expect(r.needB.toSet(), idsA.difference(idsB));
    });

    test('empty against many, in both directions', () {
      final many = [for (var i = 0; i < 300; i++) reg(1000 + i, idSeed(i))];
      final ids = many.map((r) => bytesToHex(r.id)).toSet();

      var r = chat(Negentropy([]), Negentropy(many));
      expect(r.needA.toSet(), ids);
      expect(r.haveB.toSet(), ids);
      expect(r.haveA, isEmpty);
      expect(r.needB, isEmpty);

      r = chat(Negentropy(many), Negentropy([]));
      expect(r.haveA.toSet(), ids);
      expect(r.needB.toSet(), ids);
      expect(r.needA, isEmpty);
      expect(r.haveB, isEmpty);
    });

    test('IdList with shared prefix, duplicates and order', () {
      // Same first 8 bytes: the bucket by key gathers
      // candidates and equality is confirmed byte by byte.
      Uint8List withPrefix(int rest) =>
          Uint8List.fromList([...List.filled(8, 1), ...List.filled(24, rest)]);
      final a = withPrefix(2), b = withPrefix(3), c = withPrefix(4);
      Uint8List idList(List<Uint8List> ids) => Uint8List.fromList([
        0x61, 0, 0, 2, ids.length, // infinite bound, IdList
        for (final id in ids) ...id,
      ]);
      // Own duplicate with another timestamp: have brings it
      // per record if missing, and does not break set equality.
      final neg = Negentropy([reg(100, a), reg(101, a), reg(102, b)]);
      final r = neg.reconcile(idList([b, b, c, a]));
      expect(r.have, isEmpty);
      expect(r.need.map(bytesToHex), [bytesToHex(c)]);

      final equal = Negentropy([
        reg(100, a),
        reg(101, a),
        reg(102, b),
      ]).reconcile(idList([b, a]));
      expect(equal.have, isEmpty);
      expect(equal.need, isEmpty);
      expect(equal.reply, [0x61, 0, 0, 0]); // Skip
    });

    test('large disjoint', () {
      final setA = [for (var i = 0; i < 400; i++) reg(1000 + i, idSeed(i))];
      final setB = [for (var i = 400; i < 800; i++) reg(1000 + i, idSeed(i))];
      final r = chat(Negentropy(setA), Negentropy(setB));
      expect(r.haveA.toSet(), setA.map((e) => bytesToHex(e.id)).toSet());
      expect(r.needA.toSet(), setB.map((e) => bytesToHex(e.id)).toSet());
      expect(r.rounds, lessThan(20));
    });
  });
}
