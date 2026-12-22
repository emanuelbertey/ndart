/// Console passphrase prompt for the encrypted database.
///
/// When `[database] encryption = "chacha20"` is set in
/// relay.toml, the executables obtain the passphrase in this
/// order: the environment variable named by `key_env`
/// (default `NDART_DB_KEY`, for headless/service runs), and
/// otherwise an interactive console prompt with echo turned
/// off where the terminal allows it. A new database (or a
/// plaintext one being migrated) asks twice, so a typo does
/// not lock the operator out of a database they just
/// created. With encryption off nothing is ever asked.
library;

import 'dart:io';

import 'database_encryption.dart';
import 'relay_config.dart';

/// Resolves the database passphrase for this startup, or
/// null when [RelayConfig.databaseEncrypted] is false (in
/// which case nothing is read and nothing is asked).
///
/// [databaseExists] tells a first run apart from reopening
/// an encrypted database: a new database, or a plaintext
/// one with [migratePlaintext], requires typing the
/// passphrase twice and both entries must match.
///
/// The I/O seams ([environment], [hasTerminal], [readLine],
/// [write], [setEcho]) default to the real console and exist
/// so tests can simulate stdin. Throws
/// [DatabaseEncryptionException] when encryption is on but
/// no passphrase can be obtained (no environment value and
/// no terminal, an empty entry, or a confirmation
/// mismatch); the database is never opened in plaintext as
/// a fallback.
String? databasePassphrase({
  required RelayConfig config,
  required bool databaseExists,
  bool migratePlaintext = false,
  Map<String, String>? environment,
  bool? hasTerminal,
  String? Function()? readLine,
  void Function(String)? write,
  void Function(bool)? setEcho,
  String promptLabel = 'Database passphrase: ',
  String confirmLabel = 'Repeat the database passphrase: ',
}) {
  if (!config.databaseEncrypted) return null;
  final env = environment ?? Platform.environment;
  final fromEnv = env[config.databaseKeyEnv];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  final terminal = hasTerminal ?? stdin.hasTerminal;
  if (!terminal) {
    throw DatabaseEncryptionException(
      'database encryption is on but no passphrase was '
      'provided: set ${config.databaseKeyEnv} in the '
      'environment or start from a terminal to type it',
    );
  }
  final read = readLine ?? stdin.readLineSync;
  final out = write ?? stdout.write;
  final echo = setEcho ?? _setEcho;
  String ask(String label) {
    out(label);
    echo(false);
    try {
      return read() ?? '';
    } finally {
      echo(true);
      out('\n');
    }
  }

  final passphrase = ask(promptLabel);
  if (passphrase.isEmpty) {
    throw const DatabaseEncryptionException(
      'empty database passphrase; refusing to open the '
      'database in plaintext',
    );
  }
  if (!databaseExists || migratePlaintext) {
    if (ask(confirmLabel) != passphrase) {
      throw const DatabaseEncryptionException(
        'the two database passphrases do not match; '
        'nothing was created or changed',
      );
    }
  }
  return passphrase;
}

/// True when [path] holds an existing database file with
/// content, so the prompt knows whether this startup
/// creates the database (ask twice) or reopens it (ask
/// once). A missing or zero-length file counts as new.
bool databaseFileExists(String path) {
  final file = File(path);
  return file.existsSync() && file.lengthSync() > 0;
}

void _setEcho(bool enabled) {
  try {
    stdin.echoMode = enabled;
  } on StdinException {
    // No real terminal behind stdin (pipe, IDE console):
    // the passphrase still works, it just echoes.
  }
}
