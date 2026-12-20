/// The relay server: HTTP (NIP-11 information) plus
/// WebSocket, dispatching each message to its handler.
/// Nothing else.
library;

import 'dart:convert';
import 'dart:io';

import 'sqlite_store.dart';
import 'ws_connection.dart';
import 'identity.dart';
import 'supported_nips.dart';
import 'relay_publication.dart';
import 'limits.dart';
import 'relay_config.dart';
import 'management_rpc.dart';
import 'client_ip.dart';
import 'pakrr.dart';
import 'nip19.dart';
import 'handlers/auth_handler.dart';
import 'handlers/close_handler.dart';
import 'handlers/count_handler.dart';
import 'handlers/event_handler.dart';
import 'handlers/neg_handler.dart';
import 'handlers/req_handler.dart';
import 'session.dart';
import 'console_stats.dart';

/// The relay server: HTTP (NIP-11 information document
/// and NIP-86 management RPC) plus WebSocket, dispatching
/// each message to its handler. Embed it as shown in
/// `example/main.dart`, or run the `ndart` executable.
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
  /// [verificationQueueCap], [outputQueueCap], the HTTP and
  /// upgrade rate limits, [pendingClaimsCap],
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
      int verificationQueueCap = maxVerificationQueue,
      RelayConfig? config,
      int? outputQueueCap,
      int httpBurst = httpBurstPerIp,
      int httpPerSecond = httpPerIpPerSecond,
      int upgradeBurst = upgradeBurstPerIp,
      int upgradesPerSecond = upgradesPerIpPerSecond,
      int pendingClaimsCap = maxPendingClaims,
      int negRecordsCap = maxNegRecordsPerConnection,
      int eventChainCap = maxEventChain,
      this.pingInterval = wsPingInterval,
      this.idleHttp = httpIdleInterval,
      Duration consoleStatsInterval = const Duration(minutes: 30)})
      : session = Session(store,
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
            pendingClaimsCap: pendingClaimsCap,
            negRecordsCap: negRecordsCap,
            eventChainCap: eventChainCap),
        publication = RelayPublication(
            (config ?? RelayConfig.current).copyWith(publicUrl: publicUrl),
            identity) {
    consoleStats = ConsoleStats(
        stats: session.stats,
        totalEvents: () => session.store.totalCount,
        distinctConnectedIps: () => session.distinctConnectedIps,
        connections: () => session.clients.length,
        interval: consoleStatsInterval);
  }

  /// Shared relay state: connected clients, subscriptions,
  /// limits, management state and the verification pool.
  final Session session;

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
    await session.verificationPool.start();
    await session.readerPool.start();
    _server = await HttpServer.bind(host, port);
    // Slowloris: without this, dart:io leaves a half-open
    // connection for up to 2 x 120 s (see limits.dart).
    _server!.idleTimeout = idleHttp;
    _server!.listen(_onRequest);
    // Own NIP-65/66 announcements: only if auto_push = true
    // in the TOML.
    publication.start();
    // Session statistics record every consoleStatsInterval
    // (in memory only, nothing printed).
    consoleStats.start();
  }

  /// Stops the relay: halts the self-announcement, closes
  /// every client connection, closes the HTTP server and
  /// shuts the verification pool down cleanly.
  Future<void> stop() async {
    publication.stop();
    consoleStats.stop();
    await Future.wait([
      for (final ws in session.clients.keys.toList())
        session.closeConnection(ws),
    ]);
    await _server?.close(force: true);
    // Clean pool shutdown: waits for in-flight work and kills
    // the verification and reader isolates.
    await session.verificationPool.close();
    await session.readerPool.close();
  }

  Future<void> _onRequest(HttpRequest request) async {
    // NIP-86: a blocked IP gets in neither over HTTP nor WS.
    // Behind a local Caddy the TCP IP is always 127.0.0.1 and
    // the per-IP limits would be shared by every visitor:
    // clientIp takes the real IP from X-Forwarded-For only
    // when the connecting peer is loopback.
    final ip = clientIp(request.connectionInfo?.remoteAddress.address,
        request.headers.value('x-forwarded-for'));
    if (session.management.has('blockip', ip)) {
      request.response.statusCode = 403;
      await request.response.close();
      return;
    }
    // Per-IP HTTP rate limit (NIP-11 info and NIP-86 RPC):
    // without it, flooding GET/POST competed for the main
    // thread with no cap (see limits.dart). The WS upgrade
    // does not pass through here: it has its own per-IP and
    // global rate below, with a burst larger than the
    // concurrent cap so reconnecting in a burst stays
    // legitimate. Rejected before reading a body or encoding.
    if (!WebSocketTransformer.isUpgradeRequest(request) &&
        !session.allowHttp(ip)) {
      request.response.statusCode = 429;
      request.response.headers.set('Retry-After', '1');
      // No keep-alive: if the connection stayed alive, flooding
      // would keep costing an HTTP parse plus a response per
      // request on the main thread even though nothing useful
      // is served anymore (banco/bench_nip11_http.py: 10,307
      // rejections in 3 s over the same 8 connections). By
      // closing, every retry pays for a new connection and the
      // honest client that exceeded its burst reconnects when
      // Retry-After expires.
      request.response.persistentConnection = false;
      await request.response.close();
      return;
    }
    // NIP-86: management JSON-RPC on the same URI.
    if (request.method == 'POST' &&
        (request.headers.contentType?.mimeType ==
            'application/nostr+json+rpc')) {
      await handleRpc(session, request);
      return;
    }
    // NIP-0A PAKRR gateway (experimental): PUT/GET /<npub>
    // while nip-0a is enabled in relay.toml. With the flag
    // off these paths fall through to the NIP-11 document
    // and nothing pakrr is served or accepted.
    if (session.config.experimentalEnabled('nip-0a') &&
        !WebSocketTransformer.isUpgradeRequest(request) &&
        await _pakrrGateway(request)) {
      return;
    }
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response
        ..headers.contentType = ContentType.json
        // NIP-11: CORS so any client can read the information.
        ..headers.set('Access-Control-Allow-Origin', '*')
        ..headers.set('Access-Control-Allow-Headers', 'Accept, Content-Type')
        ..headers.set('Access-Control-Allow-Methods', 'GET, OPTIONS')
        ..write(jsonEncode({
          'name': session.management.info('name') ?? session.config.name,
          'description': session.management.info('description') ??
              session.config.description,
          // NIP-11: the list lives in supported_nips.dart
          // (letter extensions apart; 19/21/27/44 are project
          // libraries; 65/66 are always served and the relay's
          // own announcement only with auto_push = true).
          'supported_nips': supportedNips,
          'supported_nip_extensions': [
            ...supportedNipExtensions,
            // Experimental NIPs declare only while enabled.
            ...session.config.experimentalNips,
          ],
          if (session.config.experimentalNips.isNotEmpty)
            'experimental_nips': [
              for (final nip in session.config.experimentalNips)
                'nip-${nip.toLowerCase()}',
            ],
          'limitation': {
            'max_message_length': session.config.maxMessage,
            'max_subscriptions': session.config.maxSubscriptions,
            'max_filters': session.config.maxFilters,
            'max_limit': session.config.maxLimit,
            'max_event_tags': session.config.maxTags,
            // NIP-11/NIP-13: 0 = no proof of work required.
            'min_pow_difficulty': session.minPowDifficulty,
            // NIP-11: maximum created_at lead in seconds over
            // the relay clock (see limits.dart).
            'created_at_upper_limit': maxCreatedAtLeadSeconds,
          },
          if (identity != null) 'pubkey': identity!.publicKey,
          if (identity != null) 'self': identity!.publicKey,
          // Icon/banner/contact: runtime NIP-86 overrides the
          // TOML; with neither, it is not declared.
          if ((session.management.info('icon') ?? session.config.iconUrl) !=
              null)
            'icon': session.management.info('icon') ?? session.config.iconUrl,
          if (session.config.bannerUrl != null)
            'banner': session.config.bannerUrl,
          if (session.config.contact != null) 'contact': session.config.contact,
          'software': session.config.software,
          'version': session.config.version,
        }));
      await request.response.close();
      return;
    }
    // Per-IP and global upgrade rate (see limits.dart): the
    // concurrent cap does not bound connect/close churn.
    // Before reserving a slot: a rate rejection takes no
    // place and does not pay for the handshake.
    final connectionIp = ip;
    // Cooldown after abuse (config reconnect_wait_seconds):
    // an IP disconnected for a full queue, excess, or a
    // sustained rate waits; one that closed normally never
    // lands here.
    final wait = session.reconnectWaitSeconds(connectionIp);
    if (wait > 0) {
      request.response.statusCode = 429;
      request.response.headers.set('Retry-After', '$wait');
      request.response.persistentConnection = false;
      await request.response.close();
      return;
    }
    if (!session.allowUpgrade(connectionIp)) {
      request.response.statusCode = 429;
      request.response.headers.set('Retry-After', '1');
      request.response.persistentConnection = false;
      await request.response.close();
      return;
    }
    // Per-IP and total connection caps (see limits.dart):
    // reserve before the upgrade, 429 without spending the
    // handshake.
    if (!session.reserveConnection(connectionIp)) {
      // Excess connections = abuse: cool the IP down.
      session.markIpAbuse(connectionIp);
      request.response.statusCode = 429;
      await request.response.close();
      return;
    }
    // Own framing with an assembly cap (ws_connection.dart):
    // dart:io delivered the message already assembled with no
    // limit, so continuation frames without FIN accumulated in
    // memory before maxMessage could reject anything (30 MiB
    // without FIN, RSS +40 MiB, banco/bench_fragmentos_ws.py),
    // and with permessage-deflate a 65 KB frame inflated to
    // 64 MB (banco/deflate.py). Here no extension is negotiated
    // and the byte cap (3x maxMessage, see ws_connection.dart)
    // is decided in the frame header: 1009 without reading
    // the payload.
    WsConnection? ws;
    try {
      ws = await WsConnection.accept(request,
          maxMessageBytes: session.config.maxMessage * 3,
          pingInterval: pingInterval);
    } catch (_) {
      session.releaseReservation(connectionIp);
      rethrow;
    }
    if (ws == null) {
      session.releaseReservation(connectionIp);
      return;
    }
    final connection = ws;
    session.register(connection, connectionIp);
    // Periodic ping inside the connection: with no pong in
    // the interval it destroys the socket and onDone frees
    // the slot and the subscriptions (see limits.dart).
    connection.messages.listen(
      (data) => _onMessage(connection, data),
      onDone: () => session.forget(connection),
      onError: (_) => session.forget(connection),
    );
  }

  /// The PAKRR gateway endpoints. Returns false when the
  /// path is not `/<npub>` so the caller serves NIP-11.
  Future<bool> _pakrrGateway(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    if (segments.length != 1 || !segments.single.startsWith('npub1')) {
      return false;
    }
    final response = request.response
      ..headers.set('Access-Control-Allow-Origin', '*')
      ..headers.set('Access-Control-Allow-Methods', 'GET, PUT, OPTIONS')
      ..headers.set('Access-Control-Expose-Headers', 'Pakrr-Dht-Stored-Nodes');
    String? pubkey;
    try {
      final decoded = decodeNip19(segments.single);
      if (decoded.type == 'npub') pubkey = decoded.special;
    } catch (_) {
      pubkey = null;
    }
    if (pubkey == null) {
      response.statusCode = 400;
      await response.close();
      return true;
    }
    switch (request.method) {
      case 'OPTIONS':
        response.statusCode = 204;
        await response.close();
      case 'GET':
        final payload = session.pakrr.payloadFor(pubkey);
        if (payload == null) {
          response.statusCode = 404;
          await response.close();
          return true;
        }
        response
          ..statusCode = 200
          ..headers.contentType =
              ContentType('application', 'pakrr.org/gateways#payload')
          ..headers.set('Cache-Control', 'public, max-age=300')
          ..add(payload);
        await response.close();
      case 'PUT':
        final body = <int>[];
        await for (final chunk in request) {
          body.addAll(chunk);
          if (body.length > pakrrMaxPayloadBytes) break;
        }
        if (body.length > pakrrMaxPayloadBytes) {
          response.statusCode = 413;
          await response.close();
          return true;
        }
        final rejection = session.pakrr.putPayload(pubkey, body);
        if (rejection == PakrrRejection.invalid) {
          response.statusCode = 400;
        } else if (rejection == PakrrRejection.older) {
          response.statusCode = 409;
        } else {
          response.statusCode = 204;
          // Stored locally only: this gateway does not join
          // the nostrline DHT, so one node (this relay)
          // acknowledged the packet.
          response.headers.set('Pakrr-Dht-Stored-Nodes', '1');
        }
        await response.close();
      default:
        response.statusCode = 405;
        await response.close();
    }
    return true;
  }

  void _onMessage(WsConnection ws, dynamic data) {
    // A connection cut for a saturated output queue (or
    // already forgotten) whose socket has not died yet: not
    // served.
    if (!session.clients.containsKey(ws)) return;
    // Rate limit before everything: flooding must not even
    // cost the JSON parse (see limits.dart; measured 926 ms
    // of waiting for a normal user without this cap).
    if (!session.allowMessage(ws)) {
      // Warn at most once per second: one NOTICE per rejection
      // let flooding force 19,929 sends with 20,000 messages
      // (see limits.dart); the rest drop silently.
      if (session.shouldWarnRateLimit(ws)) {
        session.sendText(ws, rateLimitNoticeText);
      }
      // Sustained rate limiting = abuse: cut and cool the IP.
      if (session.recordRateRejection(ws)) {
        session.forget(ws);
        ws.close(1008, 'rate-limit sostenido').ignore();
      }
      return;
    }
    // Cap before parsing: a giant message must not cost
    // JSON + hash + Schnorr + SQLite (see limits.dart).
    if (data is! String || data.length > session.config.maxMessage) {
      session.send(ws, [
        'NOTICE',
        'error: mensaje demasiado grande o no es texto '
            '(máximo ${session.config.maxMessage} caracteres)'
      ]);
      return;
    }
    // Depth before parsing: 60,000 levels in 128 KiB cost
    // ~30 ms of jsonDecode on the main thread per message
    // (see limits.dart, maxJsonDepth).
    if (jsonTooDeep(data)) {
      session.send(
          ws, ['NOTICE', 'error: JSON anidado más de $maxJsonDepth niveles']);
      return;
    }
    dynamic message;
    try {
      message = jsonDecode(data);
    } catch (_) {
      session.send(ws, ['NOTICE', 'error: JSON inválido']);
      return;
    }
    if (message is! List || message.isEmpty) {
      session.send(ws, ['NOTICE', 'error: mensaje no es una lista']);
      return;
    }
    switch (message[0]) {
      case 'EVENT':
        handleEvent(session, ws, message);
      case 'REQ':
        handleReq(session, ws, message);
      case 'CLOSE':
        handleClose(session, ws, message);
      case 'COUNT':
        handleCount(session, ws, message);
      case 'AUTH':
        handleAuth(session, ws, message);
      case 'NEG-OPEN':
        handleNegOpen(session, ws, message);
      case 'NEG-MSG':
        handleNegMsg(session, ws, message);
      case 'NEG-CLOSE':
        handleNegClose(session, ws, message);
      default:
        // No giant echo: the type can be a 100 KB string or a
        // structure that expands in full when interpolated
        // (see limits.dart, boundedEcho).
        final type = message[0];
        session.send(ws, [
          'NOTICE',
          'error: tipo desconocido '
              '${type is String ? boundedEcho(type) : type.runtimeType}'
        ]);
    }
  }
}
