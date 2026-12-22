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
import 'package:ndart/nostrc_engine.dart';
import 'package:ndart/relay_publication.dart';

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
///
/// Engine: [engine] name = "nostr+c" (the default) runs
/// the nostr+c relay written in C through FFI when its
/// prebuilt libnostrc binary is bundled for this
/// platform, storing under `<sqlite_path>.nostrc/`;
/// "dart" runs the Dart + SQLite relay. When libnostrc
/// is unavailable (for example macOS, which has no C
/// backend yet) or database encryption is on (the C
/// engine does not encrypt its store), startup falls
/// back to the Dart engine with a printed warning and
/// never breaks over the engine choice. The interactive
/// console and the NIP-65/66 auto_push publication are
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
    await _run(
      positional,
      migratePlaintext: args.contains('--migrate-plaintext-database'),
      dev: args.contains('--dev'),
    );
  } catch (e) {
    stderr.writeln('error: $e');
    exitCode = 1;
  }
}

/// Integer tuning knob from the environment: the English
/// name wins, the original Spanish name is still accepted
/// as a legacy alias so existing setups keep working.
int? _envInt(String english, String legacySpanish) => int.tryParse(
  Platform.environment[english] ?? Platform.environment[legacySpanish] ?? '',
);

Future<void> _run(
  List<String> args, {
  bool migratePlaintext = false,
  bool dev = false,
}) async {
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
  final hasToml =
      File(tomlPath).existsSync() ||
      (Platform.environment['RELAY_CONFIG'] ?? '').isNotEmpty;
  var (config, warnings) = RelayConfig.load(path: hasToml ? tomlPath : null);
  for (final warning in warnings) {
    stderr.writeln('warning: $warning');
  }
  // --dev forces [server] private = false whatever the
  // TOML says: private kinds are served and accepted
  // without AUTH, for development and fair benchmarking
  // against relays that do not gate them. It also sets
  // devMode, which relaxes exactly one validation: a
  // gift wrap whose content is not a valid NIP-44 v2
  // payload is accepted and stored, so benchmark
  // datasets with synthetic wraps measure over stored
  // data. private = false in relay.toml alone relaxes
  // nothing. Local benchmarks only, never production.
  if (dev) config = config.copyWith(privateEvents: false, devMode: true);
  final publicUrl = config.effectivePublicUrl(port);
  if (publicUrl != null) config = config.copyWith(publicUrl: publicUrl);
  // Engine choice ([engine] name, NDART_ENGINE): nostr+c
  // by default through FFI, Dart + SQLite otherwise.
  // --dev already forced privateEvents=false above, so
  // the C engine gets private_events=0 exactly like the
  // Dart engine gets the private gate off. When the C
  // engine cannot run here (no libnostrc for this
  // platform, or database encryption on, which it does
  // not support) startup falls back to the Dart engine
  // below with a clear warning; it never breaks.
  final fallbackReason = config.engineFallbackReason;
  if (fallbackReason == null) {
    final ran = await _runNostrc(
      port: port,
      path: path,
      identity: identity,
      config: config,
      dev: dev,
    );
    if (ran) return;
  } else if (config.engineIsNostrc) {
    // Selected but not usable (encryption): say so.
    // Plain engine = "dart" is a choice, not a fallback,
    // and needs no warning.
    stdout.writeln(
      'engine: nostr+c selected but $fallbackReason; '
      'falling back to the Dart engine',
    );
  }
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
    promptLabel: 'Database passphrase: ',
    confirmLabel: 'Repeat the database passphrase: ',
  );
  final store = passphrase != null
      ? SqliteStore.openEncrypted(
          path,
          DatabaseEncryption(passphrase),
          config: config,
          migratePlaintextDatabase: migrate,
        )
      : SqliteStore.open(path, config);
  // Background WAL checkpointing off the writer
  // (wal_checkpoint.dart); no-op when encrypted or
  // wal_checkpoint_mb = 0.
  store.startWalCheckpointer();
  final relay = RelayNostr(
    store,
    identity: identity,
    config: config,
    publicUrl: publicUrl,
    verificationWorkers: _envInt(
      'RELAY_VERIFICATION_ISOLATES',
      'RELAY_ISOLATES_VERIFICACION',
    ),
    verificationQueueCap:
        _envInt('RELAY_VERIFICATION_QUEUE', 'RELAY_COLA_VERIFICACION') ?? 512,
    upgradeBurst: _envInt('RELAY_UPGRADE_BURST', 'RELAY_RAFAGA_UPGRADE') ?? 120,
    upgradesPerSecond:
        _envInt('RELAY_UPGRADES_PER_SECOND', 'RELAY_UPGRADES_POR_SEGUNDO') ??
        20,
    pendingClaimsCap:
        _envInt('RELAY_MAX_PENDING_CLAIMS', 'RELAY_MAX_CLAIMS_PENDIENTES') ??
        1000,
    negRecordsCap:
        _envInt('RELAY_MAX_NEG_RECORDS', 'RELAY_MAX_REGISTROS_NEG') ?? 50000,
    pingInterval: Duration(
      seconds: switch (_envInt('RELAY_PING_SECONDS', 'RELAY_PING_SEGUNDOS')) {
        final s? when s > 0 => s,
        _ => 30,
      },
    ),
    idleHttp: Duration(
      seconds: switch (_envInt(
        'RELAY_HTTP_IDLE_SECONDS',
        'RELAY_HTTP_IDLE_SEGUNDOS',
      )) {
        final s? when s > 0 => s,
        _ => 15,
      },
    ),
  );
  await relay.listen(port: port, host: '0.0.0.0');
  stdout.writeln('engine: dart (Dart + SQLite)');
  stdout.writeln(
    'ndart listening on ws://0.0.0.0:$port  sqlite=$path'
    '${config.databaseEncrypted ? ' (ChaCha20 encrypted, key in ${config.databaseKeyEnv})' : ''}',
  );
  if (publicUrl != null) {
    stdout.writeln('public address: $publicUrl');
  }
  stdout.writeln(
    'config: ${config.name} (${config.software} '
    '${config.version}), caches ${config.totalCacheMb} MB in total '
    '(verification ${config.verificationCacheMb}, groups '
    '${config.groupsCacheMb}, counts ${config.countsCacheMb}, '
    'prepared ${config.preparedCacheMb}, sqlite '
    '${config.sqliteCacheMb}), output queue '
    '${config.outputQueueMb} MiB/connection',
  );
  stdout.writeln(
    'Schnorr verification: '
    '${relay.session.verificationPool.workers} isolates, '
    'max queue ${relay.session.verificationPool.queueCap}',
  );
  stdout.writeln(
    'WebSocket: ${relay.wsListeners} isolate(s) '
    'listening (ws_workers=${config.wsWorkers})',
  );
  stdout.writeln(
    'REQ queries: '
    '${relay.wsListeners > 1
        ? 'each WS isolate reads its own read-only SQLite'
        : relay.session.readerPool.active
        ? '${relay.session.readerPool.workers} reader isolates (read-only), max queue ${relay.session.readerPool.queueCap}'
        : 'main isolate'}'
    '${relay.wsListeners > 1 && relay.session.readerPool.active ? ' + ${relay.session.readerPool.workers} SQL readers' : ''}',
  );
  // Only the public key; the private one is never printed.
  stdout.writeln('relay identity: ${identity.publicKey}');
  stdout.writeln('npub: ${identity.npub}');
  stdout.writeln(
    'NIP-65/66 self-publication: '
    '${config.autoPush ? 'ON (auto_push=true) to '
              '${config.publicationRelays.join(', ')}' : 'off '
              '(auto_push=false)'}',
  );
  if (!config.privateEvents) {
    stdout.writeln(
      'WARNING: private=false${dev ? ' (--dev)' : ''}: '
      'private events are served and accepted WITHOUT AUTH'
      '${dev ? ', and gift wraps with invalid NIP-44 payloads are accepted and stored' : ''}; '
      'development/testing only, not for a public relay',
    );
  }
  stdout.writeln('Ctrl+C to stop.');
  // Interactive console on stdin (help, ip_list, nip_list,
  // stats, npub_stats, ban_list, ban, unban): session data
  // in memory only. Only with a real terminal, so piped
  // runs and services behave exactly as before.
  final console = stdin.hasTerminal ? attachRelayConsole(relay.session) : null;
  if (console != null) {
    stdout.writeln('console: type help to see the commands');
  }
  await ProcessSignal.sigint.watch().first;
  await console?.cancel();
  await relay.stop();
  store.close();
}

/// Runs the nostr+c C engine until Ctrl+C. Returns true
/// when it ran (the process is done), false when
/// libnostrc is unavailable here and the caller must
/// fall back to the Dart engine. The C engine keeps its
/// own data under `<sqlite path>.nostrc/`, separate
/// from the SQLite file; the relay identity and the
/// [server] identity fields carry over, thread counts
/// stay at the engine's own defaults.
Future<bool> _runNostrc({
  required int port,
  required String path,
  required RelayIdentity identity,
  required RelayConfig config,
  required bool dev,
}) async {
  final dataDir = '$path.nostrc';
  Directory(dataDir).createSync(recursive: true);
  final NostrcEngine engine;
  try {
    engine = await NostrcEngine.start(
      dataDir: dataDir,
      port: port,
      // The private key goes to the C engine in process
      // memory only, exactly as the Dart signer holds
      // it; it is never printed or written anywhere new.
      identityKeyHex: identity.keys.privateKey,
      publicUrl: config.publicUrl,
      admins: config.admins.toList(),
      minPow: config.minPow,
      // Only an explicitly configured name/description
      // goes to the C engine: there an option value is
      // fixed and wins over the NIP-86 changerelayname /
      // changerelaydescription RPC, so passing the
      // built-in defaults would silently disable those
      // RPCs (the Dart engine lets the RPC override the
      // configured initial value). Unconfigured, the C
      // engine declares its own defaults and the RPC
      // applies and persists in its data directory.
      name: config.nameExplicit ? config.name : null,
      description: config.descriptionExplicit ? config.description : null,
      iconUrl: config.iconUrl,
      contact: config.contact,
      privateEvents: config.privateEvents,
      devMode: config.devMode,
    );
  } on NostrcEngineUnavailable catch (e) {
    stdout.writeln(
      'engine: nostr+c unavailable (${e.reason}); '
      'falling back to the Dart engine',
    );
    return false;
  }
  final threads = engine.threadsUsed;
  stdout.writeln('engine: nostr+c (libnostrc, C)');
  stdout.writeln('ndart listening on ws://0.0.0.0:$port  data=$dataDir/');
  if (config.publicUrl != null) {
    stdout.writeln('public address: ${config.publicUrl}');
  }
  // The C engine declares its own software/version in
  // NIP-11, and its own name unless one was explicitly
  // configured (see the name/description note above).
  stdout.writeln(
    'config: '
    '${config.nameExplicit ? config.name : 'nostr+c'} '
    '(nostr+c engine), threads net=${threads.net} '
    'verify=${threads.verify} write=${threads.write} '
    'query=${threads.query} fanout=${threads.fanout} '
    '(engine defaults), stored events: ${engine.eventCount}',
  );
  // Only the public key; the private one is never printed.
  stdout.writeln('relay identity: ${identity.publicKey}');
  stdout.writeln('npub: ${identity.npub}');
  // NIP-65/66 self-publication runs the same under both
  // engines: it signs with the relay identity and pushes
  // to the seed relays as a client.
  final publication = RelayPublication(config, identity)..start();
  stdout.writeln(
    'NIP-65/66 self-publication: '
    '${config.autoPush ? 'ON (auto_push=true) to '
              '${config.publicationRelays.join(', ')}' : 'off '
              '(auto_push=false)'}',
  );
  if (!config.privateEvents) {
    stdout.writeln(
      'WARNING: private=false${dev ? ' (--dev)' : ''}: '
      'private events are served and accepted WITHOUT AUTH'
      '${dev ? ' (the Dart-only gift-wrap relaxation does not apply here)' : ''}; '
      'development/testing only, not for a public relay',
    );
  }
  final console = stdin.hasTerminal ? attachNostrcConsole(engine) : null;
  if (console != null) {
    stdout.writeln('console: type help to see the commands');
  }
  stdout.writeln('Ctrl+C to stop.');
  await ProcessSignal.sigint.watch().first;
  await console?.cancel();
  publication.stop();
  final stopped = await engine.stop();
  if (!stopped) {
    stderr.writeln(
      'warning: nostr+c engine did not stop '
      'within 10s; closing anyway',
    );
  }
  engine.close();
  return true;
}
