/// The relay server: HTTP (NIP-11 information) plus
/// WebSocket, dispatching each message to its handler.
/// Nothing else.
library;

import 'dart:io';

import 'sqlite_store.dart';
import 'identity.dart';
import 'relay_publication.dart';
import 'limits.dart';
import 'relay_config.dart';
import 'relay_endpoint.dart';
import 'session.dart';
import 'console_stats.dart';
import 'ws_workers.dart';

/// The relay server: HTTP (NIP-11 information document
/// and NIP-86 management RPC) plus WebSocket, dispatching
/// each message to its handler. Embed it as shown in
/// `example/main.dart`, or run the `ndart` executable.
///
/// With `ws_workers > 1` in relay.toml (default 8, capped
/// to the available cores) extra WS worker isolates
/// listen on the same port and serve their own clients
/// over read-only SQLite connections, while this isolate
/// stays the single writer (ws_workers.dart). In-memory
/// or encrypted databases, and any worker startup
/// failure, fall back to this isolate alone.
class RelayNostr {
  /// Creates a relay over the SQLite store [store].
  ///
  /// [identity] is the relay's own key pair (only its
  /// public key is exposed, in the NIP-11 document);
  /// [admins] are extra NIP-86 administrator public keys;
  /// [publicUrl] is the public `ws://` or `wss://` address
  /// used by NIP-62/86/98; [minPowDifficulty] is the
  /// minimum NIP-13 proof-of-work difficulty required from
  /// each EVENT. The remaining caps ([connectionsPerIpCap],
  /// [connectionsCap], [verificationWorkers], [readerWorkers],
  /// [wsWorkers], [verificationQueueCap], [outputQueueCap],
  /// the HTTP and upgrade rate limits, [pendingClaimsCap],
  /// [negRecordsCap] and [eventChainCap]) override
  /// [config] when given; without [config] the process-wide
  /// configuration loaded from `relay.toml` is used.
  /// [pingInterval] and [idleHttp] tune the WebSocket ping
  /// and the HTTP idle timeout. Every [consoleStatsInterval]
  /// (30 minutes by default; zero disables it) one record
  /// of total events, events added since the previous
  /// record and distinct connected IPs is kept in the
  /// in-memory session statistics, readable with the
  /// console `stats` command. Nothing is printed, nothing
  /// is written to disk, and it is never exposed over
  /// HTTP or in NIP-11.
  RelayNostr(SqliteStore store,
      {this.identity,
      Set<String>? admins,
      String? publicUrl,
      int? minPowDifficulty,
      int? connectionsPerIpCap,
      int? connectionsCap,
      int? verificationWorkers,
      int? readerWorkers,
      int? wsWorkers,
      int verificationQueueCap = maxVerificationQueue,
      RelayConfig? config,
      int? outputQueueCap,
      int httpBurst = httpBurstPerIp,
      int httpPerSecond = httpPerIpPerSecond,
      int upgradeBurst = upgradeBurstPerIp,
      int upgradesPerSecond = upgradesPerIpPerSecond,
      int? totalUpgradeBurst,
      int? totalUpgradesPerSecond,
      int pendingClaimsCap = maxPendingClaims,
      int negRecordsCap = maxNegRecordsPerConnection,
      int eventChainCap = maxEventChain,
      this.pingInterval = wsPingInterval,
      this.idleHttp = httpIdleInterval,
      Duration consoleStatsInterval = const Duration(minutes: 30)})
      : _wsWorkersOverride = wsWorkers,
        _readerWorkersOverride = readerWorkers,
        _verificationWorkersOverride = verificationWorkers,
        session = Session(store,
            identity: identity,
            admins: admins,
            publicUrl: publicUrl,
            minPowDifficulty: minPowDifficulty,
            connectionsPerIpCap: connectionsPerIpCap,
            connectionsCap: connectionsCap,
            verificationWorkers: verificationWorkers,
            readerWorkers: readerWorkers,
            verificationQueueCap: verificationQueueCap,
            config: config,
            outputQueueCap: outputQueueCap,
            httpBurst: httpBurst,
            httpPerSecond: httpPerSecond,
            upgradeBurst: upgradeBurst,
            upgradesPerSecond: upgradesPerSecond,
            totalUpgradeBurst: totalUpgradeBurst,
            totalUpgradesPerSecond: totalUpgradesPerSecond,
            pendingClaimsCap: pendingClaimsCap,
            negRecordsCap: negRecordsCap,
            eventChainCap: eventChainCap),
        publication = RelayPublication(
            (config ?? RelayConfig.current).copyWith(publicUrl: publicUrl),
            identity) {
    endpoint =
        RelayEndpoint(session, identity: identity, pingInterval: pingInterval);
    consoleStats = ConsoleStats(
        stats: session.stats,
        totalEvents: () => session.store.totalCount,
        distinctConnectedIps: () => session.distinctConnectedIps,
        connections: () => session.clients.length,
        interval: consoleStatsInterval);
  }

  final int? _wsWorkersOverride;
  final int? _readerWorkersOverride;
  final int? _verificationWorkersOverride;

  /// Shared relay state: connected clients, subscriptions,
  /// limits, management state and the verification pool.
  /// With WS workers this is the main isolate's session:
  /// its own clients plus a proxy per worker client that
  /// published an EVENT.
  final Session session;

  /// This isolate's HTTP+WS endpoint (relay_endpoint.dart).
  late final RelayEndpoint endpoint;

  /// The relay's own NIP-65/66 announcements: off unless
  /// [publication] auto_push = true in relay.toml.
  final RelayPublication publication;

  /// Periodic session statistics recorder (total events,
  /// new events, distinct connected IPs, in memory only),
  /// started by [listen] and stopped by [stop].
  late final ConsoleStats consoleStats;

  /// WebSocket ping interval used to drop dead connections
  /// (see limits.dart).
  final Duration pingInterval;

  /// HTTP idle timeout used to cut slowloris connections
  /// (see limits.dart).
  final Duration idleHttp;

  /// The relay's own identity; only its public key is
  /// exposed (NIP-11).
  final RelayIdentity? identity;
  HttpServer? _server;
  WsWorkers? _workers;

  /// Listening isolates actually running (1 = main only).
  int get wsListeners => _workers?.listeners ?? 1;

  /// SQL reader isolates actually enabled (0 = off).
  /// With WS workers active the pool is off by default
  /// (each WS isolate reads SQL itself); an explicit
  /// sql_reader_workers in relay.toml turns it back on.
  int get sqlReaderWorkers => session.readerPool.workers;

  /// Schnorr verification isolates actually enabled on
  /// the main isolate. With WS workers active each
  /// worker verifies its own EVENTs, so this pool is
  /// capped to 1 (main clients + secondary signatures)
  /// unless explicitly configured.
  int get verificationWorkers => session.verificationPool.workers;

  /// Live connections per listening isolate, main first
  /// (tests/diagnostics).
  Future<List<int>> wsConnectionCounts() async {
    final workers = _workers;
    if (workers == null) return [session.clients.length];
    return workers.connectionCounts();
  }

  /// The TCP port the server is bound to. Only valid after
  /// [listen] has completed; with port 0 this is the port
  /// the operating system assigned.
  int get port => _server!.port;

  /// Starts listening on [host]:[port] (defaults
  /// `127.0.0.1:7777`; pass `0.0.0.0` to accept clients
  /// from other machines, and port 0 to let the operating
  /// system pick a free port, readable from [port]).
  ///
  /// The signature-verification pool is started first, and
  /// the NIP-65/66 self-announcement only starts when
  /// auto_push is enabled in the configuration.
  Future<void> listen({int port = 7777, String host = '127.0.0.1'}) async {
    // Verification and reader pools ready (isolates up,
    // databases open) before accepting clients; if either
    // cannot start it falls back to the main isolate and
    // listening proceeds anyway.
    final listeners = effectiveWsListeners(
        _wsWorkersOverride ?? session.config.wsWorkers, session.store);
    // Shared bind when WS workers will join this port;
    // alone it is the classic bind.
    _server = await HttpServer.bind(host, port, shared: listeners > 1);
    // Slowloris: without this, dart:io leaves a half-open
    // connection for up to 2 x 120 s (see limits.dart).
    _server!.idleTimeout = idleHttp;
    if (listeners > 1) {
      final workers = WsWorkers(
        session: session,
        endpoint: endpoint,
        identity: identity,
        listeners: listeners,
        pingInterval: pingInterval,
        idleHttp: idleHttp,
      );
      if (await workers.start(host, _server!.port)) {
        _workers = workers;
      } else {
        // Fallback: main isolate alone on the shared bind,
        // exactly the classic behavior.
        await workers.stop();
      }
    }
    // Reader pool: with WS workers running, each WS
    // isolate already reads SQL over its own read-only
    // connection, so the separate reader pool stays off
    // by default and spends no memory; it only starts
    // when the operator explicitly set sql_reader_workers
    // in relay.toml (or passed readerWorkers in code).
    // Single-isolate mode keeps the pool as before, and
    // a worker-startup fallback lands here too.
    if (wsListeners > 1 &&
        _readerWorkersOverride == null &&
        !session.config.sqlReaderWorkersExplicit) {
      session.readerPool.disableBeforeStart();
    }
    if (wsListeners > 1 && _verificationWorkersOverride == null) {
      session.verificationPool.capBeforeStart(1);
    }
    await session.verificationPool.start();
    await session.readerPool.start();
    _server!
        .listen((request) => endpoint.handle(request), onError: (Object _) {});
    // Own NIP-65/66 announcements: only if auto_push = true
    // in the TOML.
    publication.start();
    // Session statistics record every consoleStatsInterval
    // (in memory only, nothing printed).
    consoleStats.start();
  }

  /// Stops the relay: halts the self-announcement, closes
  /// every client connection, closes the HTTP server and
  /// shuts the pools and WS workers down cleanly.
  Future<void> stop() async {
    publication.stop();
    consoleStats.stop();
    await _workers?.stop();
    _workers = null;
    await Future.wait([
      for (final ws in session.clients.keys.toList())
        session.closeConnection(ws),
    ]);
    await _server?.close(force: true);
    // Clean pool shutdown: waits for in-flight work and kills
    // the verification and reader isolates.
    // Search indexing queued in the deferral window
    // lands before shutdown completes.
    session.store.flushSearchIndex();
    await session.verificationPool.close();
    await session.readerPool.close();
  }
}
