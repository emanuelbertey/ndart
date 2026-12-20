/// Cuckoo filters (lib/cuckoo_filter.dart) on the duplicate
/// and ban paths: no false negatives, false positives only
/// cost an exact check, saturation degrades to the
/// database.
import 'dart:io';

import 'package:ndart/cuckoo_filter.dart';
import 'package:ndart/event.dart';
import 'package:ndart/management.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

String hexKey(int i) {
  // Uniform pseudo id bytes, like SHA256 output.
  var z = i * 0x9E3779B97F4A7C15 + 0x1234567;
  z = (z ^ (z >>> 30)) * 0xBF58476D1CE4E5B9;
  z = (z ^ (z >>> 27)) * 0x94D049BB133111EB;
  z = z ^ (z >>> 31);
  final a = [
    for (var s = 60; s >= 0; s -= 4) ((z >>> s) & 0xF).toRadixString(16)
  ].join();
  var w = z * 0x2545F4914F6CDD1D + 7;
  w = w ^ (w >>> 29);
  final b = [
    for (var s = 60; s >= 0; s -= 4) ((w >>> s) & 0xF).toRadixString(16)
  ].join();
  return '$a$b${'0' * 32}';
}

void main() {
  test('100k keys: no false negatives, few false positives', () {
    final filter = CuckooFilter(bytesBudget: 512 * 1024);
    for (var i = 0; i < 100000; i++) {
      expect(filter.add(hexKey(i)), isTrue);
    }
    expect(filter.saturated, isFalse);
    for (var i = 0; i < 100000; i++) {
      expect(filter.mightContain(hexKey(i)), isTrue, reason: 'key $i');
    }
    var falsePositives = 0;
    for (var i = 100000; i < 200000; i++) {
      if (filter.mightContain(hexKey(i))) falsePositives++;
    }
    // 16-bit fingerprints: measured ~0.005%; allow 10x.
    expect(falsePositives, lessThan(500));
    // Removing half keeps the other half matching.
    for (var i = 0; i < 50000; i++) {
      filter.remove(hexKey(i));
    }
    for (var i = 50000; i < 100000; i++) {
      expect(filter.mightContain(hexKey(i)), isTrue, reason: 'kept $i');
    }
  });

  test('saturated filter matches everything (degrades)', () {
    final filter = CuckooFilter(bytesBudget: 128);
    var added = 0;
    for (var i = 0; i < 100000 && !filter.saturated; i++) {
      if (filter.add(hexKey(i))) added++;
    }
    expect(filter.saturated, isTrue);
    expect(added, greaterThan(0));
    expect(filter.mightContain(hexKey(999999)), isTrue);
  });

  test('duplicate and ban paths through the filters', () async {
    final dir = await Directory.systemTemp.createTemp('relay_cuckoo');
    final config = RelayConfig(cuckooCacheMb: 1);
    final store = SqliteStore.open('${dir.path}/relay.db', config);
    final event = Event(
      id: hexKey(1),
      pubkey: hexKey(2),
      createdAt: 1700000000,
      kind: 1,
      tags: const [],
      content: 'hola',
      sig: 'f' * 128,
    );
    // New event: no match, not a duplicate, no rejection.
    expect(store.isExactDuplicate(event), isFalse);
    expect(store.save(event), isTrue);
    // Stored: match and exact duplicate detected.
    expect(store.isExactDuplicate(event), isTrue);
    expect(store.alreadyStoredWithSignature(event.id, event.sig), isTrue);
    // Same id, different content: match but exact check
    // rejects the shortcut.
    final forged = Event(
      id: event.id,
      pubkey: event.pubkey,
      createdAt: event.createdAt,
      kind: 1,
      tags: const [],
      content: 'otro',
      sig: event.sig,
    );
    expect(store.isExactDuplicate(forged), isFalse);

    final g = Management(store.db, store.prepared, config);
    final banned = hexKey(3);
    expect(g.has('banpubkey', banned), isFalse);
    // Other lists are not gated by the banned filter.
    expect(g.has('blockip', '127.0.0.1'), isFalse);
    g.addToList('banpubkey', banned, 'spam');
    expect(g.has('banpubkey', banned), isTrue);
    g.removeFromList('banpubkey', banned);
    expect(g.has('banpubkey', banned), isFalse);
    // Re-ban after unban works (filter slot was freed).
    g.addToList('banpubkey', banned);
    expect(g.has('banpubkey', banned), isTrue);

    store.close();
    await dir.delete(recursive: true);
  });
}
