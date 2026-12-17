import 'dart:io';

import 'package:ndart/database_encryption.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/identity.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/config_path.dart';

/// Uso: ndart [puerto] [ruta_sqlite] [ruta_identidad]
///
/// Todo lo ajustable vive en relay.toml (RELAY_CONFIG,
/// ./relay.toml, junto al ejecutable o en su carpeta padre;
/// ejemplo en relay.example.toml). Se lee al inicio; para
/// cambiar algo, editá y reiniciá.
///
/// El relay escucha ws:// en el puerto dado. Para wss://
/// poné tu propio proxy TLS adelante y declará la
/// dirección pública en [server] url.
///
/// Usage: ndart [port] [sqlite_path] [identity_path]
///
/// Everything adjustable lives in relay.toml (RELAY_CONFIG,
/// ./relay.toml, next to the executable or in its parent
/// folder; see relay.example.toml). It is read at startup;
/// to change anything, edit it and restart.
///
/// The relay listens on ws:// at the given port. For wss://
/// put your own TLS proxy in front and declare the public
/// address in [server] url.
Future<void> main(List<String> args) async {
  final posicionales = [
    for (final a in args)
      if (!a.startsWith('--')) a,
  ];
  try {
    await _correr(posicionales,
        migratePlaintext: args.contains('--migrate-plaintext-database'));
  } catch (e) {
    stderr.writeln('error: $e');
    exitCode = 1;
  }
}

Future<void> _correr(List<String> args, {bool migratePlaintext = false}) async {
  final puerto = args.isNotEmpty ? int.parse(args[0]) : 7777;
  final ruta = args.length > 1 ? args[1] : 'relay.db';
  final rutaIdentidad = args.length > 2 ? args[2] : 'relay_identidad.key';
  final identidad = RelayIdentity.loadOrCreate(rutaIdentidad);
  final rutaToml = resolveConfigPath(
    environment: Platform.environment,
    currentDirectory: Directory.current.path,
    executablePath: Platform.resolvedExecutable,
    exists: (r) => File(r).existsSync(),
  );
  // Sin archivo en ningún lado no es error: defaults sin aviso
  // (salvo RELAY_CONFIG apuntando a un archivo que no está).
  // No file anywhere is not an error: defaults with no warning
  // (unless RELAY_CONFIG points at a missing file).
  final hayToml = File(rutaToml).existsSync() ||
      (Platform.environment['RELAY_CONFIG'] ?? '').isNotEmpty;
  var (config, avisos) = RelayConfig.load(path: hayToml ? rutaToml : null);
  for (final aviso in avisos) {
    stderr.writeln('aviso: $aviso');
  }
  final publicUrl = config.effectivePublicUrl(puerto);
  if (publicUrl != null) config = config.copyWith(publicUrl: publicUrl);
  // [database] encryption = "chacha20": the passphrase comes
  // from the environment variable named by key_env, never
  // from relay.toml. Missing or empty fails startup clearly
  // instead of opening the database in plaintext.
  final almacen = config.databaseEncrypted
      ? SqliteStore.openEncrypted(
          ruta,
          DatabaseEncryption.fromProvider(
              () => Platform.environment[config.databaseKeyEnv]),
          config: config,
          migratePlaintextDatabase: migratePlaintext)
      : SqliteStore.open(ruta, config);
  final relay = RelayNostr(almacen,
      identidad: identidad,
      config: config,
      publicUrl: publicUrl,
      trabajadoresVerificacion: int.tryParse(
          Platform.environment['RELAY_ISOLATES_VERIFICACION'] ?? ''),
      colaVerificacion:
          int.tryParse(Platform.environment['RELAY_COLA_VERIFICACION'] ?? '') ??
              512,
      rafagaUpgrade:
          int.tryParse(Platform.environment['RELAY_RAFAGA_UPGRADE'] ?? '') ??
              120,
      upgradePorSegundo:
          int.tryParse(Platform.environment['RELAY_UPGRADES_POR_SEGUNDO'] ?? '') ??
              20,
      topeClaimsPendientes:
          int.tryParse(Platform.environment['RELAY_MAX_CLAIMS_PENDIENTES'] ?? '') ??
              1000,
      topeRegistrosNeg:
          int.tryParse(Platform.environment['RELAY_MAX_REGISTROS_NEG'] ?? '') ??
              50000,
      intervaloPing: Duration(
          seconds: switch (
              int.tryParse(Platform.environment['RELAY_PING_SEGUNDOS'] ?? '')) {
        final s? when s > 0 => s,
        _ => 30,
      }),
      idleHttp: Duration(
          seconds: switch (
              int.tryParse(Platform.environment['RELAY_HTTP_IDLE_SEGUNDOS'] ?? '')) {
        final s? when s > 0 => s,
        _ => 15,
      }));
  await relay.escuchar(puerto: puerto, host: '0.0.0.0');
  stdout.writeln('ndart escuchando ws://0.0.0.0:$puerto  sqlite=$ruta'
      '${config.databaseEncrypted ? ' (cifrada ChaCha20, clave en ${config.databaseKeyEnv})' : ''}');
  if (publicUrl != null) {
    stdout.writeln('dirección pública: $publicUrl');
  }
  stdout.writeln('config: ${config.name} (${config.software} '
      '${config.version}), caches ${config.totalCacheMb} MB en total '
      '(verificación ${config.verificationCacheMb}, grupos '
      '${config.groupsCacheMb}, conteos ${config.countsCacheMb}, '
      'preparadas ${config.preparedCacheMb}, sqlite '
      '${config.sqliteCacheMb}), cola de salida '
      '${config.outputQueueMb} MiB/conexión');
  stdout.writeln('verificación Schnorr: '
      '${relay.sesion.poolVerificacion.trabajadores} isolates, '
      'cola máxima ${relay.sesion.poolVerificacion.colaMax}');
  // Solo la pública; la privada jamás se imprime.
  // Only the public key; the private one is never printed.
  stdout.writeln('identidad del relay: ${identidad.publicKey}');
  stdout.writeln('npub: ${identidad.npub}');
  stdout.writeln('publicación propia NIP-65/66: '
      '${config.autoPush ? 'ENCENDIDA (auto_push=true) hacia '
          '${config.publicationRelays.join(', ')}' : 'apagada '
          '(auto_push=false)'}');
  stdout.writeln('Ctrl+C para detener.');
  await ProcessSignal.sigint.watch().first;
  await relay.detener();
  almacen.close();
}
