// Management in-memory cache (NIP-86 lists + vanish + NIP-11
// info): the per-EVENT checks and every info GET come from
// the cache, so addToList/removeFromList/recordVanish/setInfo
// must be visible at once and a database seeded before
// startup must load on first use.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/management.dart';
import 'package:test/test.dart';

void main() {
  test('list and vanish cache coherent with writes', () async {
    final dir = await Directory.systemTemp.createTemp('relay_management');
    final store = SqliteStore.open('${dir.path}/relay.db');
    final g = Management(store.db, store.prepared);
    final pubkey = 'a' * 64;

    expect(g.has('banpubkey', pubkey), isFalse);
    expect(g.hasAny('allowpubkey'), isFalse);
    expect(g.vanishUntil(pubkey), isNull);

    g.addToList('banpubkey', pubkey, 'spam');
    expect(g.has('banpubkey', pubkey), isTrue);
    g.removeFromList('banpubkey', pubkey);
    expect(g.has('banpubkey', pubkey), isFalse);

    g.addToList('allowpubkey', pubkey);
    expect(g.hasAny('allowpubkey'), isTrue);
    expect(g.has('allowpubkey', pubkey), isTrue);
    g.removeFromList('allowpubkey', pubkey);
    expect(g.hasAny('allowpubkey'), isFalse);

    // Vanish: the until never goes down (same MAX as the SQL).
    g.recordVanish(pubkey, 200, '{}');
    expect(g.vanishUntil(pubkey), 200);
    g.recordVanish(pubkey, 100, '{}');
    expect(g.vanishUntil(pubkey), 200);

    // Database seeded from outside before creating Management
    // (like banco/bench_allowlist.py): loads lazily on first use.
    store.db.execute(
      "INSERT INTO gestion VALUES ('banpubkey', ?, 'sembrado')",
      ['b' * 64],
    );
    store.db.execute("INSERT INTO vanish VALUES (?, 300, '{}')", ['b' * 64]);
    // Cached NIP-11 info: setInfo is visible at once, also
    // overwriting an already-read value (cache already loaded).
    expect(g.info('name'), isNull);
    g.setInfo('name', 'ndart-test');
    expect(g.info('name'), 'ndart-test');
    g.setInfo('name', 'otro-nombre');
    expect(g.info('name'), 'otro-nombre');

    final g2 = Management(store.db, store.prepared);
    expect(g2.info('name'), 'otro-nombre');
    expect(g2.has('banpubkey', 'b' * 64), isTrue);
    expect(g2.vanishUntil('b' * 64), 300);
    // And what g wrote is also in g2's database.
    expect(g2.vanishUntil(pubkey), 200);

    store.close();
    await dir.delete(recursive: true);
  });
}
