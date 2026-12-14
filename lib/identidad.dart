/// Identidad del relay: su propio par de claves Nostr.
///
/// Al arrancar, si no existe el archivo de identidad se genera con
/// Random.secure (vía ClavesNostr.generar) y la privada se guarda ahí
/// con permisos 600. Nunca va a SQLite, nunca a logs, nunca se imprime.
/// Solo se expone la pública. Generar identidad no es publicar:
/// la publicación propia NIP-65/66 solo sale con
/// [publication] auto_push = true en relay.toml (default
/// false = apagada; ver publicacion_relay.dart).
library;

import 'dart:io';

import 'bech32.dart';
import 'claves.dart';
import 'hex.dart';

/// The relay identity: its own Nostr key pair. Load or
/// create it with [IdentidadRelay.cargarOCrear]; only the
/// public key is ever exposed.
class IdentidadRelay {
  IdentidadRelay._(this.claves, this.ruta);
  final ClavesNostr claves;
  final String ruta;

  String get publica => claves.publica;
  String get npub => bech32Codificar('npub', hexABytes(claves.publica));

  /// Carga la identidad de [ruta]; si no existe, la genera y la guarda.
  static IdentidadRelay cargarOCrear(String ruta) {
    final archivo = File(ruta);
    if (archivo.existsSync()) {
      final privada = archivo.readAsStringSync().trim();
      return IdentidadRelay._(ClavesNostr.desdePrivada(privada), ruta);
    }
    final claves = ClavesNostr.generar();
    archivo.parent.createSync(recursive: true);
    // Crear vacío y bajar permisos antes de escribir la privada.
    archivo.createSync();
    _permisos600(ruta);
    archivo.writeAsStringSync('${claves.privada}\n', flush: true);
    _permisos600(ruta);
    return IdentidadRelay._(claves, ruta);
  }

  static void _permisos600(String ruta) {
    if (Platform.isWindows) {
      // Windows no tiene chmod POSIX: equivalente con icacls,
      // sin herencia y con acceso solo para el usuario actual.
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
