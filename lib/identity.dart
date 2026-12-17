/// Identidad del relay: su propio par de claves Nostr.
///
/// Al arrancar, si no existe el archivo de identidad se genera con
/// Random.secure (vía NostrKeys.generate) y la privada se guarda ahí
/// con permisos 600. Nunca va a SQLite, nunca a logs, nunca se imprime.
/// Solo se expone la pública. Generar identidad no es publicar:
/// la publicación propia NIP-65/66 solo sale con
/// [publication] auto_push = true en relay.toml (default
/// false = apagada; ver publicacion_relay.dart).
///
/// The relay identity: its own Nostr key pair.
///
/// On startup, if the identity file does not exist it is
/// generated with Random.secure (via NostrKeys.generate) and
/// the private key is stored there with 600 permissions. It
/// never goes to SQLite, never to logs, and is never printed.
/// Only the public key is exposed. Creating an identity is not
/// publishing: the relay's own NIP-65/66 publication only goes
/// out with [publication] auto_push = true in relay.toml
/// (default false = off; see publicacion_relay.dart).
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
  String get npub => bech32Encode('npub', hexABytes(keys.publicKey));

  /// Carga la identidad de [path]; si no existe, la genera y la guarda.
  ///
  /// Loads the identity from [path]; if the file does not
  /// exist, generates a new key pair and stores the private
  /// key there with restricted permissions (600 on POSIX,
  /// current-user-only ACL on Windows) before writing it.
  static RelayIdentity loadOrCreate(String path) {
    final archivo = File(path);
    if (archivo.existsSync()) {
      final privada = archivo.readAsStringSync().trim();
      return RelayIdentity._(NostrKeys.fromPrivateKey(privada), path);
    }
    final claves = NostrKeys.generate();
    archivo.parent.createSync(recursive: true);
    // Crear vacío y bajar permisos antes de escribir la privada.
    // Create it empty and restrict permissions before writing
    // the private key.
    archivo.createSync();
    _permisos600(path);
    archivo.writeAsStringSync('${claves.privateKey}\n', flush: true);
    _permisos600(path);
    return RelayIdentity._(claves, path);
  }

  static void _permisos600(String ruta) {
    if (Platform.isWindows) {
      // Windows no tiene chmod POSIX: equivalente con icacls,
      // sin herencia y con acceso solo para el usuario actual.
      // Windows has no POSIX chmod: the icacls equivalent,
      // with no inheritance and access for the current user
      // only.
      final usuario = Platform.environment['USERNAME'];
      if (usuario == null || usuario.isEmpty) return;
      final dominio = Platform.environment['USERDOMAIN'];
      final quien =
          (dominio == null || dominio.isEmpty) ? usuario : '$dominio\\$usuario';
      final r = Process.runSync(
          'icacls', [ruta, '/inheritance:r', '/grant:r', '$quien:(F)']);
      if (r.exitCode != 0) {
        throw StateError(
            'no se pudo restringir el archivo de identidad con icacls');
      }
      return;
    }
    final r = Process.runSync('chmod', ['600', ruta]);
    if (r.exitCode != 0) {
      throw StateError('no se pudo poner 600 en el archivo de identidad');
    }
  }
}
