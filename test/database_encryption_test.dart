import 'dart:io';

import 'package:ndart/database_encryption.dart';
import 'package:ndart/event.dart';
import 'package:ndart/filter.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

Event signedEvent(String content) => Event.create(
  NostrKeys.generate(),
  kind: 1,
  content: content,
  createdAt: 1700000000,
);

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ndart_enc_test');
    path = '${dir.path}/relay.db';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('encrypted database: created encrypted, reads back with the key', () {
    final event = signedEvent('secret note');
    var store = SqliteStore.openEncrypted(
      path,
      const DatabaseEncryption('correct horse'),
    );
    expect(store.save(event), isTrue);
    store.close();

    // The file is not a plaintext SQLite database and the
    // content does not appear in the clear.
    expect(isPlaintextDatabaseFile(path), isFalse);
    final bytes = File(path).readAsBytesSync();
    expect(String.fromCharCodes(bytes), isNot(contains('secret note')));

    store = SqliteStore.openEncrypted(
      path,
      const DatabaseEncryption('correct horse'),
    );
    final found = store.query([
      Filter({
        'ids': [event.id],
      }),
    ]);
    expect(found.map((e) => e.id), [event.id]);
    store.close();
  });

  test('wrong passphrase fails clearly and leaves the file untouched', () {
    final store = SqliteStore.openEncrypted(
      path,
      const DatabaseEncryption('right'),
    );
    store.save(signedEvent('x'));
    store.close();
    final before = File(path).readAsBytesSync();

    expect(
      () => SqliteStore.openEncrypted(path, const DatabaseEncryption('wrong')),
      throwsA(isA<DatabaseEncryptionException>()),
    );
    expect(File(path).readAsBytesSync(), before);
  });

  test('opening an encrypted database without the key fails clearly', () {
    SqliteStore.openEncrypted(path, const DatabaseEncryption('right')).close();
    expect(
      () => SqliteStore.open(path),
      throwsA(isA<DatabaseEncryptionException>()),
    );
  });

  test('empty or missing passphrase from a provider fails', () {
    expect(
      () => SqliteStore.openEncrypted(
        path,
        DatabaseEncryption.fromProvider(() => null),
      ),
      throwsA(isA<DatabaseEncryptionException>()),
    );
    expect(
      () => SqliteStore.openEncrypted(
        path,
        DatabaseEncryption.fromProvider(() => ''),
      ),
      throwsA(isA<DatabaseEncryptionException>()),
    );
  });

  test('passphrase with quotes works', () {
    SqliteStore.openEncrypted(
      path,
      const DatabaseEncryption("it's 'quoted'"),
    ).close();
    SqliteStore.openEncrypted(
      path,
      const DatabaseEncryption("it's 'quoted'"),
    ).close();
  });

  test('plaintext database is refused, then migrated in place', () {
    final event = signedEvent('plain note');
    var store = SqliteStore.open(path);
    expect(store.save(event), isTrue);
    store.close();
    expect(isPlaintextDatabaseFile(path), isTrue);

    expect(
      () => SqliteStore.openEncrypted(path, const DatabaseEncryption('right')),
      throwsA(isA<DatabaseEncryptionException>()),
    );
    // Refusal did not touch the plaintext database.
    expect(isPlaintextDatabaseFile(path), isTrue);

    store = SqliteStore.openEncrypted(
      path,
      const DatabaseEncryption('right'),
      migratePlaintextDatabase: true,
    );
    expect(
      store
          .query([
            Filter({
              'ids': [event.id],
            }),
          ])
          .map((e) => e.id),
      [event.id],
    );
    store.close();
    expect(isPlaintextDatabaseFile(path), isFalse);

    // And it now needs the key.
    expect(
      () => SqliteStore.open(path),
      throwsA(isA<DatabaseEncryptionException>()),
    );
    SqliteStore.openEncrypted(path, const DatabaseEncryption('right')).close();
  });

  test('without encryption everything stays plaintext as before', () {
    final store = SqliteStore.open(path);
    store.save(signedEvent('plain'));
    store.close();
    expect(isPlaintextDatabaseFile(path), isTrue);
    SqliteStore.open(path).close();
  });

  group('[database] in relay.toml', () {
    (RelayConfig, List<String>) loadToml(String toml) {
      final file = File('${dir.path}/relay.toml')..writeAsStringSync(toml);
      return RelayConfig.load(path: file.path, environment: const {});
    }

    test('defaults: no encryption, NDART_DB_KEY', () {
      final (config, warnings) = loadToml('');
      expect(config.databaseEncryption, 'none');
      expect(config.databaseEncrypted, isFalse);
      expect(config.databaseKeyEnv, 'NDART_DB_KEY');
      expect(warnings, isEmpty);
    });

    test('chacha20 with a custom key_env', () {
      final (config, warnings) = loadToml(
        '[database]\nencryption = "chacha20"\nkey_env = "MY_DB_KEY"\n',
      );
      expect(config.databaseEncrypted, isTrue);
      expect(config.databaseKeyEnv, 'MY_DB_KEY');
      expect(warnings, isEmpty);
    });

    test('spanish aliases accepted', () {
      final (config, _) = loadToml(
        '[base_de_datos]\ncifrado = "chacha20"\nclave_entorno = "CLAVE"\n',
      );
      expect(config.databaseEncrypted, isTrue);
      expect(config.databaseKeyEnv, 'CLAVE');
    });

    test('invalid encryption value warns and stays off', () {
      final (config, warnings) = loadToml('[database]\nencryption = "aes"\n');
      expect(config.databaseEncrypted, isFalse);
      expect(warnings.join(), contains('[database] encryption'));
    });
  });
}
