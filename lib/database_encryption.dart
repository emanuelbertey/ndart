/// Optional at-rest encryption of the SQLite database with
/// the ChaCha20-Poly1305 cipher scheme of
/// SQLite3MultipleCiphers (selected through the `sqlite3`
/// package build hook, `source: sqlite3mc` in pubspec.yaml).
///
/// Encryption is off unless the caller asks for it: the
/// executable reads `[database] encryption = "chacha20"` from
/// relay.toml and takes the passphrase from the environment
/// variable named by `key_env` (default `NDART_DB_KEY`), and
/// an embedding app passes a [DatabaseEncryption] to
/// `SqliteStore.openEncrypted`. The passphrase never lives in
/// relay.toml and is never logged.
library;

import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

/// Supplies the database passphrase at open time, so an app
/// can fetch it from its own secure storage instead of
/// keeping it in a plain string. Returning null or an empty
/// string is an error: opening fails instead of silently
/// falling back to a plaintext database.
typedef DatabaseKeyProvider = String? Function();

/// ChaCha20-Poly1305 encryption settings for the relay
/// database, handed to `SqliteStore.openEncrypted`:
///
/// ```dart
/// final store = SqliteStore.openEncrypted(
///   'relay.db',
///   DatabaseEncryption.fromProvider(
///     () => secureStorage.read('db-key'),
///   ),
///   config: config,
/// );
/// ```
///
/// The passphrase is stretched with PBKDF2 using
/// [kdfIterations] iterations, so the same passphrase must
/// be given on every open; a wrong or missing passphrase
/// fails with [DatabaseEncryptionException] and leaves the
/// file untouched.
class DatabaseEncryption {
  /// Encryption with a passphrase held by the caller.
  const DatabaseEncryption(String passphrase)
      : _provider = null,
        _passphrase = passphrase;

  /// Encryption whose passphrase comes from [provider] each
  /// time the database is opened.
  const DatabaseEncryption.fromProvider(DatabaseKeyProvider provider)
      : _provider = provider,
        _passphrase = null;

  final String? _passphrase;
  final DatabaseKeyProvider? _provider;

  /// The SQLite3MultipleCiphers cipher scheme used.
  static const cipher = 'chacha20';

  /// PBKDF2 iterations applied to the passphrase. Higher
  /// than the sqlite3mc default for this scheme; it is set
  /// explicitly on every open, so databases created here
  /// need the same value to reopen (ndart always sets it).
  static const kdfIterations = 256000;

  /// The passphrase for this open. Throws
  /// [DatabaseEncryptionException] when the provider
  /// returns null or an empty string.
  String resolvePassphrase() {
    final passphrase = _passphrase ?? _provider?.call();
    if (passphrase == null || passphrase.isEmpty) {
      throw const DatabaseEncryptionException(
          'database encryption is on but no passphrase was '
          'provided (empty key); refusing to open the '
          'database in plaintext');
    }
    return passphrase;
  }
}

/// Opening the database with encryption failed: no
/// passphrase, a wrong passphrase, a plaintext database
/// where an encrypted one was expected (or the reverse), or
/// a SQLite build without cipher support. The database file
/// is never modified or deleted when this is thrown.
class DatabaseEncryptionException implements Exception {
  const DatabaseEncryptionException(this.message);

  final String message;

  @override
  String toString() => 'DatabaseEncryptionException: $message';
}

/// True when [path] holds a plaintext SQLite database (the
/// standard `SQLite format 3` header). A missing or empty
/// file is not plaintext: it is a database yet to be
/// created, encrypted or not.
bool isPlaintextDatabaseFile(String path) {
  final file = File(path);
  if (!file.existsSync() || file.lengthSync() < 16) return false;
  final raf = file.openSync();
  try {
    final header = raf.readSync(16);
    return String.fromCharCodes(header) == 'SQLite format 3\x00';
  } finally {
    raf.closeSync();
  }
}

String _quoted(String passphrase) => "'${passphrase.replaceAll("'", "''")}'";

/// Fails clearly when the loaded SQLite library has no
/// cipher support (plain upstream SQLite, or a silent
/// fallback to the system library): `PRAGMA cipher` answers
/// with the active scheme only in SQLite3MultipleCiphers.
void _requireCipherSupport(Database db) {
  final rows = db.select('PRAGMA cipher');
  if (rows.isEmpty) {
    throw const DatabaseEncryptionException(
        'the loaded SQLite library has no encryption '
        'support (PRAGMA cipher returned nothing); build '
        'with the sqlite3mc source selected in the sqlite3 '
        'hook user defines');
  }
}

/// Applies the ChaCha20 key to a just-opened [db] and
/// verifies it by reading the schema: a wrong passphrase
/// (or a plaintext file) raises
/// [DatabaseEncryptionException] here, before any table is
/// created or written.
void applyDatabaseEncryption(Database db, DatabaseEncryption encryption) {
  _requireCipherSupport(db);
  final passphrase = encryption.resolvePassphrase();
  db.execute("PRAGMA cipher = '${DatabaseEncryption.cipher}'");
  db.execute('PRAGMA kdf_iter = ${DatabaseEncryption.kdfIterations}');
  db.execute('PRAGMA key = ${_quoted(passphrase)}');
  try {
    db.select('SELECT count(*) FROM sqlite_master');
  } on SqliteException {
    throw const DatabaseEncryptionException(
        'cannot open the encrypted database: wrong '
        'passphrase, or the file is not a ChaCha20-encrypted '
        'ndart database');
  }
}

/// Encrypts the existing plaintext database at [path] in
/// place with [encryption] (sqlite3mc `PRAGMA rekey`), so
/// its events survive the switch. The WAL is checkpointed
/// and journaling drops back to delete mode first, because
/// rekeying rewrites the whole file; the caller reopens the
/// database afterwards, which restores WAL.
void migratePlaintextDatabaseFile(String path, DatabaseEncryption encryption) {
  final passphrase = encryption.resolvePassphrase();
  final db = sqlite3.open(path);
  try {
    _requireCipherSupport(db);
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    db.execute('PRAGMA journal_mode = DELETE');
    db.execute("PRAGMA cipher = '${DatabaseEncryption.cipher}'");
    db.execute('PRAGMA kdf_iter = ${DatabaseEncryption.kdfIterations}');
    db.execute('PRAGMA rekey = ${_quoted(passphrase)}');
    // Read back under the new key before closing, so a
    // failed migration is reported here, not at next start.
    db.select('SELECT count(*) FROM sqlite_master');
  } on SqliteException catch (e) {
    throw DatabaseEncryptionException(
        'migrating the plaintext database to ChaCha20 '
        'encryption failed (${e.message}); the file was left '
        'as it was');
  } finally {
    db.close();
  }
  if (isPlaintextDatabaseFile(path)) {
    throw const DatabaseEncryptionException(
        'migrating the plaintext database to ChaCha20 '
        'encryption did not take effect; refusing to '
        'continue');
  }
}
