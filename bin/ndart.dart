import 'dart:io';

import 'package:ndart/database_encryption.dart';
import 'package:ndart/passphrase_prompt.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/identity.dart';
import 'package:ndart/relay.dart';
import 'package:ndart/config_path.dart';
import 'package:ndart/cli.dart';
import 'package:ndart/console.dart';

/// Usage: ndart [--dev] [port] [sqlite_path] [identity_path]
///        ndart ban/unban NPUB [sqlite_path] [reason...]
///        ndart list [sqlite_path]
///        ndart help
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
  // Moderation commands run and exit without listening;
  // anything else (no args, a port, ...) starts the relay
  // exactly as before. See cli.dart.
  if (args.isNotEmpty && cliCommands.contains(args.first)) {
    exitCode = runCli(args);
    return;
  }
  final positional = [
    for (final a in args)
      if (!a.startsWith('--')) a,
  ];
  try {
    await _run(positional,
        migratePlaintext: args.contains('--migrate-plaintext-database'),
        dev: args.contains('--dev'));
  } catch (e) {
    stderr.writeln('error: $e');
    exitCode = 1;
  }
}

Future<void> _run(List<String> args,
    {bool migratePlaintext = false, bool dev = false}) async {
  final port = args.isNotEmpty ? int.parse(args[0]) : 7777;
  final path = args.length > 1 ? args[1] : 'relay.db';
  final identityPath = args.length > 2 ? args[2] : 'relay_identidad.key';
  final identity = RelayIdentity.loadOrCreate(identityPath);
  final tomlPath = resolveConfigPath(
    environment: Platform.environment,
    currentDirectory: Directory.current.path,
    executablePath: Platform.resolvedExecutable,
    exists: (r) => File(r).existsSync(),
  );
  // No file anywhere is not an error: defaults with no warning
  // (unless RELAY_CONFIG points at a missing file).
  final hasToml = File(tomlPath).existsSync() ||
      (Platform.environment['RELAY_CONFIG'] ?? '').isNotEmpty;
  var (config, warnings) = RelayConfig.load(path: hasToml ? tomlPath : null);
  for (final warning in warnings) {
    stderr.writeln('aviso: $warning');
  }
  // --dev forces [server] private = false whatever the
  // TOML says: private kinds are served and accepted
  // without AUTH, for development and fair benchmarking
  // against relays that do not gate them.
  if (dev) config = config.copyWith(privateEvents: false);
  final publicUrl = config.effectivePublicUrl(port);
  if (publicUrl != null) config = config.copyWith(publicUrl: publicUrl);
  // [database] encryption = "chacha20": the passphrase
  // comes from the environment variable named by key_env
  // when set, otherwise it is asked on the console (echo
  // off, twice for a new database or a plaintext one being
  // migrated); never from relay.toml. An existing
  // plaintext database is migrated in place automatically,
  // keeping its events. No passphrase fails startup
  // clearly instead of opening the database in plaintext.
  final migrate = migratePlaintext || isPlaintextDatabaseFile(path);
  final passphrase = databasePassphrase(
    config: config,
    databaseExists: databaseFileExists(path),
    migratePlaintext: migrate,
    promptLabel: 'Contraseña de la base de datos: ',
    confirmLabel: 'Repetí la contraseña de la base de datos: ',
  );
  final store = passphrase != null
      ? SqliteStore.openEncrypted(path, DatabaseEncryption(passphrase),
          config: config, migratePlaintextDatabase: migrate)
      : SqliteStore.open(path, config);
  final relay = RelayNostr(store,
      identity: identity,
      config: config,
      publicUrl: publicUrl,
      verificationWorkers: int.tryParse(
          Platform.environment['RELAY_ISOLATES_VERIFICACION'] ?? ''),
      verificationQueueCap:
          int.tryParse(Platform.environment['RELAY_COLA_VERIFICACION'] ?? '') ??
              512,
      upgradeBurst:
          int.tryParse(Platform.environment['RELAY_RAFAGA_UPGRADE'] ?? '') ??
              120,
      upgradesPerSecond:
          int.tryParse(Platform.environment['RELAY_UPGRADES_POR_SEGUNDO'] ?? '') ??
              20,
      pendingClaimsCap:
          int.tryParse(Platform.environment['RELAY_MAX_CLAIMS_PENDIENTES'] ?? '') ??
              1000,
      negRecordsCap:
          int.tryParse(Platform.environment['RELAY_MAX_REGISTROS_NEG'] ?? '') ??
              50000,
      pingInterval: Duration(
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
  await relay.listen(port: port, host: '0.0.0.0');
  stdout.writeln('ndart escuchando ws://0.0.0.0:$port  sqlite=$path'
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
      '${relay.session.verificationPool.workers} isolates, '
      'cola máxima ${relay.session.verificationPool.queueCap}');
  stdout.writeln('WebSocket: ${relay.wsListeners} isolate(s) '
      'escuchando (ws_workers=${config.wsWorkers})');
  stdout.writeln('consultas REQ: '
      '${relay.wsListeners > 1 ? 'cada isolate WS lee su SQLite de solo lectura' : relay.session.readerPool.active ? '${relay.session.readerPool.workers} isolates lectores (solo lectura), cola máxima ${relay.session.readerPool.queueCap}' : 'isolate principal'}'
      '${relay.wsListeners > 1 && relay.session.readerPool.active ? ' + ${relay.session.readerPool.workers} lectores SQL' : ''}');
  // Only the public key; the private one is never printed.
  stdout.writeln('identidad del relay: ${identity.publicKey}');
  stdout.writeln('npub: ${identity.npub}');
  stdout.writeln('publicación propia NIP-65/66: '
      '${config.autoPush ? 'ENCENDIDA (auto_push=true) hacia '
          '${config.publicationRelays.join(', ')}' : 'apagada '
          '(auto_push=false)'}');
  if (!config.privateEvents) {
    stdout.writeln('AVISO: private=false${dev ? ' (--dev)' : ''}: '
        'los eventos privados se sirven y aceptan SIN AUTH; '
        'solo para desarrollo/pruebas, no para un relay público');
  }
  stdout.writeln('Ctrl+C para detener.');
  // Interactive console on stdin (help, ip_list, nip_list,
  // stats, npub_stats, ban_list, ban, unban): session data
  // in memory only. Only with a real terminal, so piped
  // runs and services behave exactly as before.
  final console = stdin.hasTerminal ? attachRelayConsole(relay.session) : null;
  if (console != null) {
    stdout.writeln('consola: escribí help para ver los comandos');
  }
  await ProcessSignal.sigint.watch().first;
  await console?.cancel();
  await relay.stop();
  store.close();
}
