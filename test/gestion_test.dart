/// Cache en memoria de Gestion (listas NIP-86 + vanish + info
/// NIP-11): los chequeos por EVENT y cada GET de la info salen
/// del cache, así que poner/quitar/registrarVanish/ponerInfo
/// tienen que verse al instante y una base sembrada antes de
/// arrancar tiene que cargarse al primer uso.
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/gestion.dart';
import 'package:test/test.dart';

void main() {
  test('cache de listas y vanish coherente con las escrituras', () async {
    final dir = await Directory.systemTemp.createTemp('relay_gestion');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final g = Gestion(almacen.db);
    final pubkey = 'a' * 64;

    expect(g.tiene('banpubkey', pubkey), isFalse);
    expect(g.hayAlguno('allowpubkey'), isFalse);
    expect(g.vanishHasta(pubkey), isNull);

    g.poner('banpubkey', pubkey, 'spam');
    expect(g.tiene('banpubkey', pubkey), isTrue);
    g.quitar('banpubkey', pubkey);
    expect(g.tiene('banpubkey', pubkey), isFalse);

    g.poner('allowpubkey', pubkey);
    expect(g.hayAlguno('allowpubkey'), isTrue);
    expect(g.tiene('allowpubkey', pubkey), isTrue);
    g.quitar('allowpubkey', pubkey);
    expect(g.hayAlguno('allowpubkey'), isFalse);

    // Vanish: el hasta nunca baja (mismo MAX que el SQL).
    g.registrarVanish(pubkey, 200, '{}');
    expect(g.vanishHasta(pubkey), 200);
    g.registrarVanish(pubkey, 100, '{}');
    expect(g.vanishHasta(pubkey), 200);

    // Base sembrada por fuera antes de crear Gestion (como
    // banco/bench_allowlist.py): se carga perezoso al primer uso.
    almacen.db.execute(
        "INSERT INTO gestion VALUES ('banpubkey', ?, 'sembrado')",
        ['b' * 64]);
    almacen.db
        .execute("INSERT INTO vanish VALUES (?, 300, '{}')", ['b' * 64]);
    // Info NIP-11 cacheada: ponerInfo se ve al instante, también
    // pisando un valor ya leído (cache ya cargado).
    expect(g.info('name'), isNull);
    g.ponerInfo('name', 'ndart-test');
    expect(g.info('name'), 'ndart-test');
    g.ponerInfo('name', 'otro-nombre');
    expect(g.info('name'), 'otro-nombre');

    final g2 = Gestion(almacen.db);
    expect(g2.info('name'), 'otro-nombre');
    expect(g2.tiene('banpubkey', 'b' * 64), isTrue);
    expect(g2.vanishHasta('b' * 64), 300);
    // Y lo escrito por g también está en la base de g2.
    expect(g2.vanishHasta(pubkey), 200);

    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
