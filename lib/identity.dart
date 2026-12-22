/// The relay identity: its own Nostr key pair.
///
/// On startup, if the identity file does not exist it is
/// generated with Random.secure (via NostrKeys.generate) and
/// the private key is stored there with 600 permissions. It
/// never goes to SQLite, never to logs, and is never printed.
/// Only the public key is exposed. Creating an identity is not
/// publishing: the relay's own NIP-65/66 publication only goes
/// out with [publication] auto_push = true in relay.toml
/// (default false = off; see relay_publication.dart).
library;

import 'dart:io';

import 'bech32.dart';
import 'keys.dart';
import 'hex.dart';

/// The relay identity: its own Nostr key pair. Load or
/// create it with [RelayIdentity.loadOrCreate]; only the
/// public key is ever exposed.
class RelayIdentity {
  RelayIdentity._(this.keys, this.path);

  /// The relay key pair. The private key stays in memory and
  /// in the identity file; never log or publish it.
  final NostrKeys keys;

  /// Path of the identity file holding the private key.
  final String path;

  /// The relay public key, hex encoded.
  String get publicKey => keys.publicKey;

  /// The relay public key, bech32 encoded as an `npub`.
  String get npub => bech32Encode('npub', hexToBytes(keys.publicKey));

  /// Loads the identity from [path]; if the file does not
  /// exist, generates a new key pair and stores the private
  /// key there with restricted permissions (600 on POSIX,
  /// current-user-only ACL on Windows) before writing it.
  static RelayIdentity loadOrCreate(String path) {
    final file = File(path);
    if (file.existsSync()) {
      final storedPrivateKey = file.readAsStringSync().trim();
      return RelayIdentity._(NostrKeys.fromPrivateKey(storedPrivateKey), path);
    }
    final keyPair = NostrKeys.generate();
    file.parent.createSync(recursive: true);
    // Create it empty and restrict permissions before writing
    // the private key.
    file.createSync();
    _chmod600(path);
    file.writeAsStringSync('${keyPair.privateKey}\n', flush: true);
    _chmod600(path);
    return RelayIdentity._(keyPair, path);
  }

  static void _chmod600(String path) {
    if (Platform.isWindows) {
      // Windows has no POSIX chmod: the icacls equivalent,
      // with no inheritance and access for the current user
      // only.
      final user = Platform.environment['USERNAME'];
      if (user == null || user.isEmpty) return;
      final domain = Platform.environment['USERDOMAIN'];
      final accountName = (domain == null || domain.isEmpty)
          ? user
          : '$domain\\$user';
      final r = Process.runSync('icacls', [
        path,
        '/inheritance:r',
        '/grant:r',
        '$accountName:(F)',
      ]);
      if (r.exitCode != 0) {
        throw StateError(
          'no se pudo restringir el archivo de identidad con icacls',
        );
      }
      return;
    }
    final r = Process.runSync('chmod', ['600', path]);
    if (r.exitCode != 0) {
      throw StateError('no se pudo poner 600 en el archivo de identidad');
    }
  }
}
