import 'dart:io';

import 'package:ndart/database_encryption.dart';
import 'package:ndart/passphrase_prompt.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:test/test.dart';

RelayConfig encrypted() => const RelayConfig(databaseEncryption: 'chacha20');

void main() {
  group('databasePassphrase', () {
    test('encryption off never asks, even with a terminal', () {
      var reads = 0;
      final result = databasePassphrase(
        config: const RelayConfig(),
        databaseExists: false,
        environment: const {},
        hasTerminal: true,
        readLine: () {
          reads++;
          return 'secreta';
        },
        write: (_) {},
        setEcho: (_) {},
      );
      expect(result, isNull);
      expect(reads, 0);
    });

    test('environment value wins and nothing is asked', () {
      var reads = 0;
      final result = databasePassphrase(
        config: encrypted(),
        databaseExists: false,
        environment: const {'NDART_DB_KEY': 'del-entorno'},
        hasTerminal: true,
        readLine: () {
          reads++;
          return 'tecleada';
        },
        write: (_) {},
        setEcho: (_) {},
      );
      expect(result, 'del-entorno');
      expect(reads, 0);
    });

    test('new database asks twice with echo off', () {
      final lines = ['secreta', 'secreta'];
      final echoes = <bool>[];
      final labels = <String>[];
      final result = databasePassphrase(
        config: encrypted(),
        databaseExists: false,
        environment: const {},
        hasTerminal: true,
        readLine: () => lines.removeAt(0),
        write: labels.add,
        setEcho: echoes.add,
      );
      expect(result, 'secreta');
      expect(echoes, [false, true, false, true]);
      expect(labels.first, contains('passphrase'));
    });

    test('existing database asks once', () {
      final lines = ['secreta'];
      final result = databasePassphrase(
        config: encrypted(),
        databaseExists: true,
        environment: const {},
        hasTerminal: true,
        readLine: () => lines.removeAt(0),
        write: (_) {},
        setEcho: (_) {},
      );
      expect(result, 'secreta');
      expect(lines, isEmpty);
    });

    test('migration asks twice even if the database exists', () {
      final lines = ['secreta', 'secreta'];
      final result = databasePassphrase(
        config: encrypted(),
        databaseExists: true,
        migratePlaintext: true,
        environment: const {},
        hasTerminal: true,
        readLine: () => lines.removeAt(0),
        write: (_) {},
        setEcho: (_) {},
      );
      expect(result, 'secreta');
      expect(lines, isEmpty);
    });

    test('mismatched confirmation fails', () {
      final lines = ['secreta', 'otra'];
      expect(
        () => databasePassphrase(
          config: encrypted(),
          databaseExists: false,
          environment: const {},
          hasTerminal: true,
          readLine: () => lines.removeAt(0),
          write: (_) {},
          setEcho: (_) {},
        ),
        throwsA(isA<DatabaseEncryptionException>()),
      );
    });

    test('empty entry fails', () {
      expect(
        () => databasePassphrase(
          config: encrypted(),
          databaseExists: true,
          environment: const {},
          hasTerminal: true,
          readLine: () => '',
          write: (_) {},
          setEcho: (_) {},
        ),
        throwsA(isA<DatabaseEncryptionException>()),
      );
    });

    test('no terminal and no environment fails clearly', () {
      expect(
        () => databasePassphrase(
          config: encrypted(),
          databaseExists: true,
          environment: const {},
          hasTerminal: false,
          readLine: () => 'secreta',
          write: (_) {},
          setEcho: (_) {},
        ),
        throwsA(
          isA<DatabaseEncryptionException>().having(
            (e) => e.message,
            'message',
            contains('NDART_DB_KEY'),
          ),
        ),
      );
    });
  });

  group('three startup paths', () {
    late Directory dir;
    late String path;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('ndart_prompt_');
      path = '${dir.path}/relay.db';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    // What the executables do on startup.
    SqliteStore startup(List<String> typed) {
      final config = encrypted();
      final migrate = isPlaintextDatabaseFile(path);
      final passphrase = databasePassphrase(
        config: config,
        databaseExists: databaseFileExists(path),
        migratePlaintext: migrate,
        environment: const {},
        hasTerminal: true,
        readLine: () => typed.removeAt(0),
        write: (_) {},
        setEcho: (_) {},
      )!;
      return SqliteStore.openEncrypted(
        path,
        DatabaseEncryption(passphrase),
        config: config,
        migratePlaintextDatabase: migrate,
      );
    }

    test('plaintext database migrates automatically', () {
      SqliteStore.open(path).close();
      expect(isPlaintextDatabaseFile(path), isTrue);
      // Asked twice: first time this database gets a key.
      startup(['secreta', 'secreta']).close();
      expect(isPlaintextDatabaseFile(path), isFalse);
    });

    test('already encrypted database opens with one entry', () {
      startup(['secreta', 'secreta']).close();
      startup(['secreta']).close();
    });

    test('wrong passphrase on encrypted database fails untouched', () {
      startup(['secreta', 'secreta']).close();
      final before = File(path).readAsBytesSync();
      expect(
        () => startup(['mala']),
        throwsA(isA<DatabaseEncryptionException>()),
      );
      expect(File(path).readAsBytesSync(), before);
    });
  });
}
