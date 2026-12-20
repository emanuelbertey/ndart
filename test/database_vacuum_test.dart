/// [database] vacuum = true: VACUUM de una sola vez al
/// arrancar; al terminar reescribe el TOML a false
/// preservando comentarios y el resto, la segunda
/// apertura no repite, y un TOML no escribible avisa
/// sin tumbar el arranque.
library;

import 'dart:io';

import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test('parseo: default, true, alias e inválido', () async {
    final dir = await Directory.systemTemp.createTemp('vacuum_parse');
    addTearDown(() => dir.delete(recursive: true));
    final toml = File('${dir.path}/relay.toml');

    toml.writeAsStringSync('[database]\nraw = false\n');
    var (config, warnings) = RelayConfig.load(path: toml.path);
    expect(config.databaseVacuum, isFalse);
    expect(warnings.where((w) => w.contains('vacuum')), isEmpty);

    toml.writeAsStringSync('[database]\nvacuum = true\n');
    (config, warnings) = RelayConfig.load(path: toml.path);
    expect(config.databaseVacuum, isTrue);
    expect(config.sourcePath, toml.path);

    toml.writeAsStringSync('[base_de_datos]\nvaciar = true\n');
    (config, _) = RelayConfig.load(path: toml.path);
    expect(config.databaseVacuum, isTrue);

    toml.writeAsStringSync('[database]\nvacuum = "si"\n');
    (config, warnings) = RelayConfig.load(path: toml.path);
    expect(config.databaseVacuum, isFalse);
    expect(warnings.any((w) => w.contains('vacuum')), isTrue);
  });

  test(
      'arranque con vacuum=true: corre, reescribe a false, '
      'segunda apertura normal', () async {
    final dir = await Directory.systemTemp.createTemp('vacuum_run');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = '${dir.path}/relay.db';
    // Base con páginas libres: tabla grande borrada.
    final db = sqlite3.open(dbPath);
    db.execute('CREATE TABLE junk (x TEXT)');
    db.execute("INSERT INTO junk SELECT hex(randomblob(500)) "
        'FROM (SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 '
        'UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8)');
    for (var i = 0; i < 10; i++) {
      db.execute('INSERT INTO junk SELECT x FROM junk');
    }
    db.execute('DROP TABLE junk');
    db.close();
    final sizeBefore = File(dbPath).lengthSync();

    final toml = File('${dir.path}/relay.toml');
    toml.writeAsStringSync('# mi relay\n'
        '[server]\n'
        'name = "prueba" # comentario\n'
        '\n'
        '[database]\n'
        'raw = false\n'
        'vacuum = true # una vez\n'
        '\n'
        '[moderation]\n'
        'banned_pubkeys = []\n');

    final (config, _) = RelayConfig.load(path: toml.path);
    expect(config.databaseVacuum, isTrue);
    final store = SqliteStore.open(dbPath, config);
    addTearDown(store.close);

    final rewritten = toml.readAsStringSync();
    expect(rewritten, contains('vacuum = false # una vez'));
    expect(rewritten, contains('# mi relay'));
    expect(rewritten, contains('name = "prueba" # comentario'));
    expect(rewritten, contains('banned_pubkeys = []'));
    expect(File(dbPath).lengthSync(), lessThan(sizeBefore));

    // Segunda apertura: el flag ya está en false.
    final (config2, _) = RelayConfig.load(path: toml.path);
    expect(config2.databaseVacuum, isFalse);
  });

  test('TOML no escribible: avisa y el relay abre igual', () async {
    // Root ignores the 444 mode below and rewrites the
    // file anyway, so the premise cannot be set up.
    final uid = Process.runSync('id', ['-u']).stdout.toString().trim();
    if (uid == '0') {
      markTestSkipped('running as root: chmod 444 does not block writes');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('vacuum_ro');
    addTearDown(() async {
      await Process.run('chmod', ['-R', 'u+w', dir.path]);
      await dir.delete(recursive: true);
    });
    final dbPath = '${dir.path}/relay.db';
    final toml = File('${dir.path}/relay.toml');
    toml.writeAsStringSync('[database]\nvacuum = true\n');
    final (config, _) = RelayConfig.load(path: toml.path);
    await Process.run('chmod', ['444', toml.path]);

    final store = SqliteStore.open(dbPath, config);
    addTearDown(store.close);
    // No se pudo reescribir: el flag sigue en true.
    expect(toml.readAsStringSync(), contains('vacuum = true'));
  });
}
