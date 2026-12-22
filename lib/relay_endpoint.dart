/// One listening endpoint of the relay: HTTP (NIP-11,
/// NIP-86 RPC, PAKRR gateway) plus WebSocket upgrade and
/// message dispatch, over one [Session].
///
/// The main isolate runs one endpoint; with
/// `ws_workers > 1` each WS worker isolate runs its own
/// endpoint on the same shared port with its own session
/// over a read-only store (ws_workers.dart). The hooks
/// below are how a worker differs: EVENTs forward to the
/// single writer on the main isolate, plain HTTP proxies
/// there (RPC and PAKRR write), and upgrade admission is
/// decided by the shard owner of the client IP so the
/// per-IP cap stays exact no matter which isolate the
/// kernel handed the connection to. With no hooks set
/// this is exactly the classic single-isolate behavior.
library;

import 'dart:convert';
import 'dart:io';

import 'ws_connection.dart';
import 'identity.dart';
import 'supported_nips.dart';
import 'limits.dart';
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
import 'event.dart';
import 'yyjson_native.dart';

/// HTTP+WS endpoint over [session]; see the library doc.
class RelayEndpoint {
  RelayEndpoint(
    this.session, {
    this.identity,
    this.pingInterval = wsPingInterval,
    this.admitUpgrade,
    this.releaseUpgrade,
    this.proxyHttp,
    this.forwardEvent,
    this.onRegister,
    this.onForget,
    this.beforeRead,
  });

  /// Session state of this isolate (clients, subs, limits).
  final Session session;

  /// Relay identity for the NIP-11 document.
  final RelayIdentity? identity;

  /// WebSocket ping interval (see limits.dart).
  final Duration pingInterval;

  /// Shard-owner admission for a WS upgrade from an IP:
  /// null admits, otherwise the HTTP status and
  /// Retry-After seconds to answer. Null hook means the
  /// session's own counters decide (single isolate).
  Future<({int status, int retryAfter})?> Function(String ip)? admitUpgrade;

  /// Releases an admission made through [admitUpgrade]
  /// when the upgrade then fails.
  void Function(String ip)? releaseUpgrade;

  /// Proxies a plain-HTTP request to the main isolate;
  /// true when handled there.
  Future<bool> Function(HttpRequest request)? proxyHttp;

  /// Forwards an EVENT message to the single writer
  /// instead of handling it here.
  void Function(
    WsConnection ws,
    List<dynamic> message,
    String raw,
    Event? parsedEvent,
  )?
  forwardEvent;

  /// A connection registered here (worker bookkeeping).
  void Function(WsConnection ws, String ip)? onRegister;

  /// A connection forgotten here (worker bookkeeping).
  void Function(WsConnection ws)? onForget;

  /// Runs before REQ/COUNT/NEG-OPEN dispatch (a worker
  /// refreshes group/management copies if the database
  /// changed under it).
  void Function()? beforeRead;

  final _admittedIps = <WsConnection, String>{};

  void _forget(WsConnection ws) {
    session.forget(ws);
    final ip = _admittedIps.remove(ws);
    if (ip != null) _release(ip);
    onForget?.call(ws);
  }

  void _release(String ip) {
    final release = releaseUpgrade;
    if (release != null) {
      release(ip);
    } else {
      session.releaseReservation(ip);
    }
  }

  /// Entry point from the HttpServer listener, which
  /// discards the returned future: any error escaping here
  /// (a client cutting mid-response is the common one:
  /// broken pipe on response.close) would be unhandled and
  /// kill the isolate. A dead client costs only its
  /// request; the response close is best-effort.
  Future<void> handle(HttpRequest request) async {
    try {
      await _handle(request);
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _handle(HttpRequest request) async {
    // NIP-86: a blocked IP gets in neither over HTTP nor WS.
    // Behind a local Caddy the TCP IP is always 127.0.0.1 and
    // the per-IP limits would be shared by every visitor:
    // clientIp takes the real IP from X-Forwarded-For only
    // when the connecting peer is loopback.
    final ip = clientIp(
      request.connectionInfo?.remoteAddress.address,
      request.headers.value('x-forwarded-for'),
    );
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
      // is served anymore (external bench: 10,307
      // rejections in 3 s over the same 8 connections). By
      // closing, every retry pays for a new connection and the
      // honest client that exceeded its burst reconnects when
      // Retry-After expires.
      request.response.persistentConnection = false;
      await request.response.close();
      return;
    }
    // WS worker: plain HTTP (NIP-11, NIP-86 RPC, PAKRR)
    // is answered by the main isolate, the single writer;
    // blockip and the per-IP HTTP rate above already ran
    // here. True means the proxy answered.
    final proxy = proxyHttp;
    if (proxy != null &&
        !WebSocketTransformer.isUpgradeRequest(request) &&
        await proxy(request)) {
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
        await pakrrGateway(request)) {
      return;
    }
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response
        ..headers.contentType = ContentType.json
        // NIP-11: CORS so any client can read the information.
        ..headers.set('Access-Control-Allow-Origin', '*')
        ..headers.set('Access-Control-Allow-Headers', 'Accept, Content-Type')
        ..headers.set('Access-Control-Allow-Methods', 'GET, OPTIONS')
        ..write(
          jsonEncode({
            'name': session.management.info('name') ?? session.config.name,
            'description':
                session.management.info('description') ??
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
            if (session.config.contact != null)
              'contact': session.config.contact,
            'software': session.config.software,
            'version': session.config.version,
          }),
        );
      await request.response.close();
      return;
    }
    final connectionIp = ip;
    final admit = admitUpgrade;
    if (admit != null) {
      // Multi-isolate: the shard owner of this IP decides
      // (cooldown, upgrade rate, per-IP cap exact in its
      // RAM, global cap from the synced estimate), because
      // the kernel, not the IP hash, chose this isolate.
      final rejection = await admit(connectionIp);
      // Admitted: released in _forget when it ends.
      if (rejection != null) {
        request.response.statusCode = rejection.status;
        if (rejection.retryAfter > 0) {
          request.response.headers.set(
            'Retry-After',
            '${rejection.retryAfter}',
          );
        }
        request.response.persistentConnection = false;
        await request.response.close();
        return;
      }
    } else {
      // Per-IP and global upgrade rate (see limits.dart): the
      // concurrent cap does not bound connect/close churn.
      // Before reserving a slot: a rate rejection takes no
      // place and does not pay for the handshake.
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
    }
    // Own framing with an assembly cap (ws_connection.dart):
    // dart:io delivered the message already assembled with no
    // limit, so continuation frames without FIN accumulated in
    // memory before maxMessage could reject anything (30 MiB
    // without FIN, RSS +40 MiB, an external bench),
    // and with permessage-deflate a 65 KB frame inflated to
    // 64 MB (external bench). Here no extension is negotiated
    // and the byte cap (3x maxMessage, see ws_connection.dart)
    // is decided in the frame header: 1009 without reading
    // the payload.
    WsConnection? ws;
    try {
      ws = await WsConnection.accept(
        request,
        maxMessageBytes: session.config.maxMessage * 3,
        pingInterval: pingInterval,
      );
    } catch (_) {
      // Handshake failed (client cut): release and drop
      // the request, never propagate into the listener.
      _release(connectionIp);
      return;
    }
    if (ws == null) {
      _release(connectionIp);
      return;
    }
    final connection = ws;
    session.register(connection, connectionIp);
    if (admitUpgrade != null) _admittedIps[connection] = connectionIp;
    onRegister?.call(connection, connectionIp);
    // Periodic ping inside the connection: with no pong in
    // the interval it destroys the socket and onDone frees
    // the slot and the subscriptions (see limits.dart).
    connection.messages.listen(
      (data) => onMessage(connection, data),
      onDone: () => _forget(connection),
      onError: (_) => _forget(connection),
    );
  }

  /// The PAKRR gateway endpoints. Returns false when the
  /// path is not `/<npub>` so the caller serves NIP-11.
  Future<bool> pakrrGateway(HttpRequest request) async {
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
          ..headers.contentType = ContentType(
            'application',
            'pakrr.org/gateways#payload',
          )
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

  void onMessage(WsConnection ws, dynamic data) {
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
        _forget(ws);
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
            '(máximo ${session.config.maxMessage} caracteres)',
      ]);
      return;
    }
    // Depth before parsing: 60,000 levels in 128 KiB cost
    // ~30 ms of jsonDecode on the main thread per message
    // (see limits.dart, maxJsonDepth).
    if (jsonTooDeep(data)) {
      session.send(ws, [
        'NOTICE',
        'error: JSON anidado más de $maxJsonDepth niveles',
      ]);
      return;
    }
    // Clean EVENT messages parse in C (yyjson) when the
    // prebuilt binary is bundled; the fields arrive
    // extracted and Dart does not re-parse. Anything else
    // returns null and the Dart parse below decides, with
    // its exact current rejections.
    if (session.config.nativeJson && _looksLikeEvent(data)) {
      final event = nativeParseEventMessage(data);
      if (event != null) {
        final forward = forwardEvent;
        if (forward != null) {
          forward(ws, const ['EVENT'], data, event);
        } else {
          handleEvent(session, ws, const ['EVENT'], parsedEvent: event);
        }
        return;
      }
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
        final forward = forwardEvent;
        if (forward != null) {
          forward(ws, message, data, null);
        } else {
          handleEvent(session, ws, message);
        }
      case 'REQ':
        beforeRead?.call();
        handleReq(session, ws, message);
      case 'CLOSE':
        handleClose(session, ws, message);
      case 'COUNT':
        beforeRead?.call();
        handleCount(session, ws, message);
      case 'AUTH':
        handleAuth(session, ws, message);
      case 'NEG-OPEN':
        beforeRead?.call();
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
              '${type is String ? boundedEcho(type) : type.runtimeType}',
        ]);
    }
  }
}

/// Cheap sniff: does [data] start with `["EVENT"` (any
/// spacing)? Only then is the C parser worth calling;
/// every other message goes straight to the Dart parse.
bool _looksLikeEvent(String data) {
  var i = 0;
  while (i < data.length && data.codeUnitAt(i) <= 0x20) {
    i++;
  }
  if (i >= data.length || data.codeUnitAt(i) != 0x5B) return false;
  i++;
  while (i < data.length && data.codeUnitAt(i) <= 0x20) {
    i++;
  }
  return data.startsWith('"EVENT"', i);
}
