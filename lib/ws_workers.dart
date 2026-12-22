/// WebSocket worker isolates: several isolates listening
/// on the same port, each serving its own clients end to
/// end, with the main isolate as the single writer.
///
/// Shape (Emanuel's design, 2026-12-19):
/// - `[server] ws_workers` (default 8) is the total
///   number of listening isolates, main included; the
///   runtime caps it to the available cores and falls
///   back to 1 when the database is in memory or
///   encrypted. 0 or 1 is the classic single isolate.
/// - Each worker accepts on the shared port (Dart shared
///   bind), frames WebSocket, parses, rate-limits and
///   answers REQ/COUNT/NEG/AUTH/CLOSE from its own
///   read-only SQLite connection (WAL: many readers, one
///   writer), and delivers live broadcast to its own
///   subscriptions with the same privacy gates.
/// - EVENT goes to the main isolate, the single writer:
///   validation, gates, storing, OK and broadcast
///   origination stay exactly where they were, against a
///   remote proxy connection (WsConnection.remote), so
///   duplicate/replaceable/deletion order does not
///   change. Accepted events are announced to every
///   worker for local delivery; the announcement also
///   keeps each worker's known-ids cuckoo copy current.
/// - Plain HTTP landing on a worker proxies to the main
///   isolate (NIP-11, NIP-86 RPC and PAKRR write there).
/// - Per-IP admission belongs to the shard owner of the
///   IP (ws_shard.dart): exact count, upgrade rate and
///   cooldown in that isolate's RAM, asked once at
///   connect time. Nobody asks the main isolate per
///   message. The global cap rides an async-synced
///   estimate.
/// - Management changes (ban/unban through RPC or
///   console) are announced to workers, which drop their
///   copies (banned-pubkey cuckoo included) and reload
///   from SQLite; a database-generation check before
///   reads also catches group changes. A banned pubkey
///   never escapes: EVENT gates run on the main isolate
///   against the authoritative lists.
/// - NIP-43 invite claims are minted by the main
///   isolate on demand (exact global cap); workers
///   never write.
///
/// Fallback is total at startup: if workers cannot start
/// the relay serves from the main isolate alone, exactly
/// as before. A worker that dies later drops only its
/// own clients; the rest keep listening on the port.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart' hide Session;

import 'event.dart';
import 'handlers/event_broadcast.dart';
import 'handlers/event_handler.dart';
import 'identity.dart';
import 'relay_endpoint.dart';
import 'session.dart';
import 'sqlite_store.dart';
import 'ws_connection.dart';
import 'ws_shard.dart';
import 'yyjson_native.dart';

/// Listening isolates that actually start for
/// [configured] `ws_workers` on this machine: capped to
/// the available cores, 1 when disabled or when the
/// store cannot be opened read-only by workers
/// (in-memory or encrypted database).
int effectiveWsListeners(int configured, SqliteStore store) {
  if (configured <= 1) return 1;
  if (store.databasePath == null ||
      store.databasePath == ':memory:' ||
      store.databaseEncrypted) {
    return 1;
  }
  final cores = Platform.numberOfProcessors;
  return configured > cores ? cores : configured;
}

class _WorkerHandle {
  Isolate? isolate;
  SendPort? port;
  final responses = ReceivePort();
  final errors = ReceivePort();
  final exit = ReceivePort();
  var ready = false;
}

/// Main-isolate side of the WS workers: spawns them,
/// routes admission to shard owners, receives forwarded
/// EVENTs against proxy connections, announces accepted
/// events and management changes, and proxies nothing
/// itself (workers proxy HTTP to [internalPort]).
class WsWorkers {
  WsWorkers({
    required this.session,
    required this.endpoint,
    required this.identity,
    required this.listeners,
    required this.pingInterval,
    required this.idleHttp,
  }) : shard = ShardState(
         perIpCap: session.connectionsPerIpCap,
         globalCap: session.connectionsCap,
         reconnectWaitSeconds: session.config.reconnectWaitSeconds,
         upgradeBurst: session.upgradeBurst,
         upgradesPerSecond: session.upgradesPerSecond,
         totalUpgradeBurst: session.totalUpgradeBurst,
         totalUpgradesPerSecond: session.totalUpgradesPerSecond,
       );

  final Session session;
  final RelayEndpoint endpoint;
  final RelayIdentity? identity;

  /// Total listening isolates, main included (> 1 here).
  final int listeners;
  final Duration pingInterval;
  final Duration idleHttp;

  /// This isolate's shard-owner state (index 0).
  final ShardState shard;

  final _workers = <_WorkerHandle>[];
  final _mainPort = ReceivePort();
  HttpServer? _internal;
  var _started = false;
  var _stopped = false;

  /// Proxy connections for worker clients that sent an
  /// EVENT, by worker connection id.
  final _proxies = <String, WsConnection>{};
  final _proxyIps = <String, String>{};
  final _pendingAuth = <String, Set<String>>{};
  final _pendingChallenges = <String, String>{};

  /// Internal HTTP port workers proxy plain HTTP to.
  int get internalPort => _internal?.port ?? 0;

  /// Workers that reported ready.
  int get readyWorkers => _workers.where((w) => w.ready).length;

  List<SendPort?> get _peerPorts => [
    _mainPort.sendPort,
    for (final w in _workers) w.port,
  ];

  /// Starts the internal HTTP server and the worker
  /// isolates on [host]:[port] (the main server must
  /// already be bound shared on that port). Returns true
  /// when every worker is listening; false leaves the
  /// relay on the main isolate alone.
  Future<bool> start(String host, int port) async {
    if (_started) return readyWorkers == listeners - 1;
    _started = true;
    try {
      _internal = await HttpServer.bind('127.0.0.1', 0);
      _internal!.idleTimeout = idleHttp;
      _internal!.listen(
        (request) => endpoint.handle(request),
        onError: (Object _) {},
      );
      _mainPort.listen(_onWorkerMessage);
      for (var i = 1; i < listeners; i++) {
        _workers.add(_WorkerHandle());
      }
      for (var i = 0; i < _workers.length; i++) {
        await _spawn(_workers[i], i + 1, host, port);
      }
      // Workers announce their port, then wait for the
      // peer list before binding, so admission routing is
      // complete before the first client lands.
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (_workers.any((w) => w.port == null) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      if (_workers.any((w) => w.port == null)) return false;
      final peers = _peerPorts;
      for (var i = 0; i < _workers.length; i++) {
        _workers[i].port!.send(['init', peers, internalPort]);
      }
      while (_workers.any((w) => !w.ready) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      if (_workers.any((w) => !w.ready)) return false;
      _wireMainHooks();
      return true;
    } catch (e) {
      stderr.writeln(
        'ws workers could not start ($e); '
        'serving from the main isolate alone',
      );
      return false;
    }
  }

  Future<void> _spawn(_WorkerHandle w, int index, String host, int port) async {
    w.responses.listen((message) {
      if (message is SendPort) w.port = message;
      if (message == 'ready') w.ready = true;
    });
    w.errors.listen((e) {
      stderr.writeln('ws worker $index error: $e');
      _workerDied(index);
    });
    w.exit.listen((_) => _workerDied(index));
    final config = session.config;
    w.isolate = await Isolate.spawn(
      _wsWorker,
      [
        _mainPort.sendPort,
        w.responses.sendPort,
        index,
        listeners,
        host,
        port,
        session.store.databasePath,
        configToMap(config),
        identity?.path,
        pingInterval.inMilliseconds,
        idleHttp.inMilliseconds,
        session.connectionsPerIpCap,
        session.connectionsCap,
        session.upgradeBurst,
        session.upgradesPerSecond,
        session.outputQueueCap,
        session.pendingClaimsCap,
        session.negRecordsCap,
      ],
      onError: w.errors.sendPort,
      onExit: w.exit.sendPort,
      // A worker dying (an unhandled socket error under
      // load) must drop only its own clients, as the
      // library doc promises: with the default fatal
      // errors the whole relay process exits with it
      // (observed 2026-12-20: connection reset in worker
      // 3 took the relay down, exit 255).
      errorsAreFatal: false,
    );
  }

  void _workerDied(int index) {
    if (_stopped) return;
    // Its clients are gone with it; forget their proxies.
    // The remaining isolates keep the shared port.
    final prefix = '$index:';
    for (final id
        in _proxies.keys.where((k) => k.startsWith(prefix)).toList()) {
      final proxy = _proxies.remove(id)!;
      _proxyIps.remove(id);
      _pendingAuth.remove(id);
      session.forget(proxy);
      proxy.remoteEnded();
    }
  }

  void _wireMainHooks() {
    session.externalReservations = true;
    session.onIpAbuse = (ip) => _routeAbuse(ip);
    endpoint.admitUpgrade = _admit;
    endpoint.releaseUpgrade = _release;
    endpoint.onForget = (ws) {
      // Main-isolate clients release through the endpoint's
      // admitted-IP tracking; nothing extra here.
    };
    session.onBroadcast = _announce;
    session.onChallengeIssued = (ws, challenge) {
      for (final entry in _proxies.entries) {
        if (entry.value == ws) {
          final index = int.parse(entry.key.split(':').first);
          if (index >= 1 && index <= _workers.length) {
            _workers[index - 1].port?.send(['challenge', entry.key, challenge]);
          }
          break;
        }
      }
    };
    session.management.onListChange = () {
      for (final w in _workers) {
        w.port?.send(['managementChanged']);
      }
    };
  }

  // --- Admission routing (main as requester and owner) ---

  Future<({int status, int retryAfter})?> _admit(String ip) async {
    final owner = ipShard(ip, listeners);
    if (owner == 0) {
      final rejection = shard.admit(ip);
      if (rejection == null) _broadcastDelta(1);
      return rejection;
    }
    final port = _peerPorts[owner];
    if (port == null) return (status: 429, retryAfter: 1);
    final reply = ReceivePort();
    port.send(['reserve', ip, reply.sendPort]);
    try {
      final answer =
          await reply.first.timeout(const Duration(seconds: 2)) as List;
      if (answer[0] == true) return null;
      return (status: answer[1] as int, retryAfter: answer[2] as int);
    } catch (_) {
      return (status: 429, retryAfter: 1);
    } finally {
      reply.close();
    }
  }

  void _release(String ip) {
    final owner = ipShard(ip, listeners);
    if (owner == 0) {
      shard.release(ip);
      _broadcastDelta(-1);
    } else {
      _peerPorts[owner]?.send(['release', ip]);
    }
  }

  void _routeAbuse(String ip) {
    final owner = ipShard(ip, listeners);
    if (owner == 0) {
      shard.abuse(ip);
    } else {
      _peerPorts[owner]?.send(['abuse', ip]);
    }
  }

  void _broadcastDelta(int delta) {
    for (final w in _workers) {
      w.port?.send(['globalDelta', delta]);
    }
  }

  /// Announces an accepted event to the workers for
  /// local broadcast. One microtask later: the OK to
  /// the publisher rides the async output pump, whose
  /// wake microtask was queued just before this one,
  /// so the OK bytes reach the publisher's worker
  /// before the announce and a subscribed publisher
  /// sees OK before its own event, exactly as in
  /// single-isolate mode. No timer: a client REQ sent
  /// after the OK can never overtake the announce and
  /// receive the event twice (history plus live).
  void _announce(Event event) {
    scheduleMicrotask(() {
      final json = event.toJson();
      for (final w in _workers) {
        w.port?.send(['broadcast', json]);
      }
    });
  }

  String? _mintClaim() {
    if (session.management.claimCount() >= session.pendingClaimsCap) {
      return null;
    }
    final rnd = Random.secure();
    final claim = List.generate(
      16,
      (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    session.management.createClaim(claim);
    return claim;
  }

  // --- Messages from workers ---

  void _onWorkerMessage(dynamic message) {
    if (message is! List || message.isEmpty) return;
    switch (message[0]) {
      case 'reserve':
        // Main is the shard owner for this IP.
        final ip = message[1] as String;
        final rejection = shard.admit(ip);
        if (rejection == null) _broadcastDelta(1);
        (message[2] as SendPort).send(
          rejection == null
              ? [true]
              : [false, rejection.status, rejection.retryAfter],
        );
      case 'release':
        shard.release(message[1] as String);
        _broadcastDelta(-1);
      case 'abuse':
        shard.abuse(message[1] as String);
      case 'globalDelta':
        shard.applyDelta(message[1] as int);
      case 'connOpen':
        _proxyIps[message[1] as String] = message[2] as String;
      case 'challenge':
        final proxy = _proxies[message[1] as String];
        if (proxy != null) {
          session.challenges[proxy] = message[2] as String;
        } else {
          _pendingChallenges[message[1] as String] = message[2] as String;
        }
      case 'auth':
        final id = message[1] as String;
        final pubkey = message[2] as String;
        final proxy = _proxies[id];
        if (proxy != null) {
          session.authenticated.putIfAbsent(proxy, () => {}).add(pubkey);
        } else {
          _pendingAuth.putIfAbsent(id, () => {}).add(pubkey);
        }
      case 'event':
        _forwardedEvent(
          message[1] as String,
          message[2] as String,
          message.length > 3 && message[3] == true,
        );
      case 'connClosed':
        final id = message[1] as String;
        _pendingAuth.remove(id);
        _proxyIps.remove(id);
        final proxy = _proxies.remove(id);
        if (proxy != null) {
          session.forget(proxy);
          proxy.remoteEnded();
        }
      case 'claim':
        // Mint one invite claim on demand, exact cap.
        (message[1] as SendPort).send(_mintClaim());
      case 'statsReply':
        final completer = _statsWaiters.remove(message[1] as int);
        completer?.complete(message[2] as int);
    }
  }

  final _statsWaiters = <int, Completer<int>>{};
  var _statsSequence = 0;

  /// Live connections per listening isolate, main first
  /// (tests/diagnostics).
  Future<List<int>> connectionCounts() async {
    final counts = <int>[session.clients.length - _proxies.length];
    for (final w in _workers) {
      if (w.port == null) {
        counts.add(0);
        continue;
      }
      final id = ++_statsSequence;
      final completer = Completer<int>();
      _statsWaiters[id] = completer;
      w.port!.send(['stats', id]);
      counts.add(
        await completer.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => -1,
        ),
      );
    }
    return counts;
  }

  void _forwardedEvent(String connId, String raw, bool preVerified) {
    var proxy = _proxies[connId];
    if (proxy == null) {
      final workerIndex = int.parse(connId.split(':').first);
      proxy = WsConnection.remote(
        onSendBytes: (bytes) {
          if (workerIndex >= 1 && workerIndex <= _workers.length) {
            _workers[workerIndex - 1].port?.send([
              'sendBytes',
              connId,
              TransferableTypedData.fromList([bytes]),
            ]);
          }
        },
        onClose: (code, reason) {
          if (workerIndex >= 1 && workerIndex <= _workers.length) {
            _workers[workerIndex - 1].port?.send([
              'closeConn',
              connId,
              code,
              reason,
            ]);
          }
        },
      );
      _proxies[connId] = proxy;
      session.register(proxy, _proxyIps[connId] ?? '');
      final auth = _pendingAuth.remove(connId);
      if (auth != null && auth.isNotEmpty) {
        session.authenticated[proxy] = auth;
      }
      final challenge = _pendingChallenges.remove(connId);
      if (challenge != null) session.challenges[proxy] = challenge;
    }
    // The worker already applied its per-connection rate
    // limit and size/depth caps before forwarding; parse
    // again here and run the exact EVENT handler.
    if (session.config.nativeJson) {
      final event = nativeParseEventMessage(raw);
      if (event != null) {
        handleEvent(
          session,
          proxy,
          const ['EVENT'],
          signaturePreVerified: preVerified,
          parsedEvent: event,
        );
        return;
      }
    }
    dynamic message;
    try {
      message = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (message is List && message.isNotEmpty && message[0] == 'EVENT') {
      handleEvent(session, proxy, message, signaturePreVerified: preVerified);
    }
  }

  /// Stops the workers and the internal HTTP server.
  Future<void> stop() async {
    _stopped = true;
    for (final w in _workers) {
      w.port?.send(['stop']);
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    for (final w in _workers) {
      w.isolate?.kill(priority: Isolate.immediate);
      w.responses.close();
      w.errors.close();
      w.exit.close();
    }
    for (final proxy in _proxies.values) {
      session.forget(proxy);
      proxy.remoteEnded();
    }
    _proxies.clear();
    await _internal?.close(force: true);
    _mainPort.close();
  }
}

/// WS worker isolate entry point. Arguments:
/// [mainPort, statusPort, index, listeners, host, port,
/// dbPath, configMap, identityPath, pingSeconds,
/// perIpCap, globalCap, upgradeBurst, upgradesPerSecond,
/// outputQueueCap, pendingClaimsCap, negRecordsCap].
/// It announces its port on statusPort, waits for the
/// init message (peer ports, internal HTTP port,
/// internal HTTP port), binds the shared port and
/// announces ready.
void _wsWorker(List<Object?> args) {
  final mainPort = args[0] as SendPort;
  final statusPort = args[1] as SendPort;
  final index = args[2] as int;
  final listeners = args[3] as int;
  final host = args[4] as String;
  final port = args[5] as int;
  final dbPath = args[6] as String;
  var config = configFromMap((args[7] as Map).cast<String, Object?>());
  final identityPath = args[8] as String?;
  final pingMs = args[9] as int;
  final idleMs = args[10] as int;

  // Cache budgets split across listening isolates so the
  // configured MB totals stay the totals (each isolate
  // holds its own copies).
  int share(int mb) => mb ~/ listeners < 1 ? 1 : mb ~/ listeners;
  config = config.copyWith(
    groupsCacheMb: share(config.groupsCacheMb),
    countsCacheMb: share(config.countsCacheMb),
    queriesCacheMb: share(config.queriesCacheMb),
    cuckooCacheMb: share(config.cuckooCacheMb),
    preparedCacheMb: share(config.preparedCacheMb),
    sqliteCacheMb: share(config.sqliteCacheMb),
  );

  final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
  db.execute('PRAGMA busy_timeout = 5000');
  db.execute('PRAGMA cache_size = -${config.sqliteCacheKiB}');
  final store = SqliteStore(db, config, dbPath, false, true);
  final identity = identityPath == null
      ? null
      : RelayIdentity.loadOrCreate(identityPath);
  final session = Session(
    store,
    identity: identity,
    config: config,
    verificationWorkers: 0,
    readerWorkers: 0,
    connectionsPerIpCap: args[11] as int,
    connectionsCap: args[12] as int,
    upgradeBurst: args[13] as int,
    upgradesPerSecond: args[14] as int,
    outputQueueCap: args[15] as int,
    pendingClaimsCap: args[16] as int,
    negRecordsCap: args[17] as int,
    seedModeration: false,
  );
  session.externalReservations = true;

  final shard = ShardState(
    perIpCap: session.connectionsPerIpCap,
    globalCap: session.connectionsCap,
    reconnectWaitSeconds: config.reconnectWaitSeconds,
    upgradeBurst: session.upgradeBurst,
    upgradesPerSecond: session.upgradesPerSecond,
    totalUpgradeBurst: session.totalUpgradeBurst,
    totalUpgradesPerSecond: session.totalUpgradesPerSecond,
  );

  var peers = <SendPort?>[];
  var internalPort = 0;
  final conns = <WsConnection, String>{};
  final byId = <String, WsConnection>{};
  var sequence = 0;
  var lastDataVersion = store.prepared.generation().$2;

  void broadcastDelta(int delta) {
    for (var i = 0; i < peers.length; i++) {
      if (i != index) peers[i]?.send(['globalDelta', delta]);
    }
  }

  void routeRelease(String ip) {
    final owner = ipShard(ip, listeners);
    if (owner == index) {
      shard.release(ip);
      broadcastDelta(-1);
    } else {
      peers[owner]?.send(['release', ip]);
    }
  }

  void routeAbuse(String ip) {
    final owner = ipShard(ip, listeners);
    if (owner == index) {
      shard.abuse(ip);
    } else {
      peers[owner]?.send(['abuse', ip]);
    }
  }

  session.onIpAbuse = routeAbuse;
  session.nextClaim = () async {
    final reply = ReceivePort();
    mainPort.send(['claim', reply.sendPort]);
    try {
      return await reply.first.timeout(const Duration(seconds: 2)) as String?;
    } catch (_) {
      return null;
    } finally {
      reply.close();
    }
  };
  session.onChallengeIssued = (ws, challenge) {
    final id = conns[ws];
    if (id != null) mainPort.send(['challenge', id, challenge]);
  };
  session.onAuthenticated = (ws, pubkey) {
    final id = conns[ws];
    if (id != null) mainPort.send(['auth', id, pubkey]);
  };

  void refreshCopies() {
    final version = store.prepared.generation().$2;
    if (version != lastDataVersion) {
      lastDataVersion = version;
      session.globalGroupCache.invalidate();
      session.management.dropCaches();
    }
  }

  late final RelayEndpoint endpoint;
  endpoint = RelayEndpoint(
    session,
    identity: identity,
    pingInterval: Duration(milliseconds: pingMs),
    admitUpgrade: (ip) async {
      final owner = ipShard(ip, listeners);
      if (owner == index) {
        final rejection = shard.admit(ip);
        if (rejection == null) broadcastDelta(1);
        return rejection;
      }
      final peer = peers[owner];
      if (peer == null) return (status: 429, retryAfter: 1);
      final reply = ReceivePort();
      peer.send(['reserve', ip, reply.sendPort]);
      try {
        final answer =
            await reply.first.timeout(const Duration(seconds: 2)) as List;
        if (answer[0] == true) return null;
        return (status: answer[1] as int, retryAfter: answer[2] as int);
      } catch (_) {
        return (status: 429, retryAfter: 1);
      } finally {
        reply.close();
      }
    },
    releaseUpgrade: routeRelease,
    proxyHttp: (request) async {
      // Plain HTTP to the main isolate's internal server,
      // carrying the real client IP as X-Forwarded-For
      // (trusted there because the peer is loopback).
      final ip = request.connectionInfo?.remoteAddress.address ?? '';
      final forwarded = request.headers.value('x-forwarded-for');
      final client = HttpClient();
      try {
        final uri = Uri.parse(
          'http://127.0.0.1:$internalPort${request.uri.path}'
          '${request.uri.hasQuery ? '?${request.uri.query}' : ''}',
        );
        final outgoing = await client.openUrl(request.method, uri);
        request.headers.forEach((name, values) {
          if (name == 'content-length') return;
          for (final value in values) {
            outgoing.headers.add(name, value);
          }
        });
        // Original Host, so NIP-98 u-tag validation sees
        // the public host:port, not the internal one.
        final host = request.headers.value('host');
        if (host != null) outgoing.headers.set('host', host);
        outgoing.headers.set('x-forwarded-for', forwarded ?? ip);
        await outgoing.addStream(request);
        final incoming = await outgoing.close();
        request.response.statusCode = incoming.statusCode;
        incoming.headers.forEach((name, values) {
          if (name == 'transfer-encoding' || name == 'content-length') {
            return;
          }
          for (final value in values) {
            request.response.headers.add(name, value);
          }
        });
        await request.response.addStream(incoming);
        await request.response.close();
      } catch (_) {
        try {
          request.response.statusCode = 502;
          await request.response.close();
        } catch (_) {}
      } finally {
        client.close();
      }
      return true;
    },
    forwardEvent: (ws, message, raw, parsedEvent) {
      final id = conns[ws];
      if (id == null) return;
      // All-terrain WS isolate: IP already read from
      // this socket by the endpoint, cuckoo copies and
      // read-only SQL local, and the outer Schnorr
      // signature verified here; only what must be
      // written travels to the main isolate.
      final pre = preVerifyEvent(
        session,
        ws,
        message,
        parsedEvent: parsedEvent,
      );
      if (pre == PreVerify.rejected) return;
      mainPort.send(['event', id, raw, pre == PreVerify.verified]);
    },
    onRegister: (ws, ip) {
      final id = '$index:${++sequence}';
      conns[ws] = id;
      byId[id] = ws;
      mainPort.send(['connOpen', id, ip]);
    },
    onForget: (ws) {
      final id = conns.remove(ws);
      if (id != null) {
        byId.remove(id);
        mainPort.send(['connClosed', id]);
      }
    },
    beforeRead: refreshCopies,
  );

  final port_ = ReceivePort();
  statusPort.send(port_.sendPort);
  HttpServer? server;
  port_.listen((message) async {
    if (message is! List || message.isEmpty) return;
    switch (message[0]) {
      case 'init':
        peers = (message[1] as List).cast<SendPort?>();
        internalPort = message[2] as int;
        server = await HttpServer.bind(host, port, shared: true);
        server!.idleTimeout = Duration(milliseconds: idleMs);
        server!.listen(
          (request) => endpoint.handle(request),
          onError: (Object _) {},
        );
        statusPort.send('ready');
      case 'challenge':
        final ws = byId[message[1] as String];
        if (ws != null) {
          session.challenges[ws] = message[2] as String;
        }
      case 'broadcast':
        refreshCopies();
        final event = Event.fromJson(message[1]);
        if (event != null) {
          store.noteKnownId(event.id);
          broadcastEvent(session, event);
        }
      case 'managementChanged':
        session.management.dropCaches();
        lastDataVersion = store.prepared.generation().$2;
      case 'sendBytes':
        final ws = byId[message[1] as String];
        if (ws != null) {
          final bytes = (message[2] as TransferableTypedData)
              .materialize()
              .asUint8List();
          session.sendBytes(ws, bytes);
        }
      case 'closeConn':
        final ws = byId[message[1] as String];
        if (ws != null) {
          session.forget(ws);
          ws.close(message[2] as int, message[3] as String).ignore();
        }
      case 'reserve':
        final ip = message[1] as String;
        final rejection = shard.admit(ip);
        if (rejection == null) broadcastDelta(1);
        (message[2] as SendPort).send(
          rejection == null
              ? [true]
              : [false, rejection.status, rejection.retryAfter],
        );
      case 'release':
        shard.release(message[1] as String);
        broadcastDelta(-1);
      case 'abuse':
        shard.abuse(message[1] as String);
      case 'globalDelta':
        shard.applyDelta(message[1] as int);
      case 'stats':
        mainPort.send(['statsReply', message[1], session.clients.length]);
      case 'stop':
        await server?.close(force: true);
        Isolate.exit();
    }
  });
}
