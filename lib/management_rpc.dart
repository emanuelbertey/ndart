/// NIP-86 Relay Management API: JSON-RPC over HTTP on the same URI
/// as the WebSocket, authorized with a NIP-98 event (kind 27235,
/// u/method/payload tags) signed by an admin (the relay identity
/// or a configured admin). Without a valid admin: 401.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'access.dart';
import 'http_authorization.dart';
import 'group_cache.dart';
import 'limits.dart';
import 'verification_pool.dart';
import 'session.dart';

/// The NIP-86 method names this relay supports, returned as-is
/// by the `supportedmethods` RPC call.
const methods86 = [
  'supportedmethods',
  'banpubkey',
  'unbanpubkey',
  'listbannedpubkeys',
  'allowpubkey',
  'unallowpubkey',
  'listallowedpubkeys',
  'createrole',
  'editrole',
  'deleterole',
  'assignrole',
  'unassignrole',
  'listclaims',
  'createclaim',
  'deleteclaim',
  'listeventsneedingmoderation',
  'allowevent',
  'unallowevent',
  'banevent',
  'unbanevent',
  'listbannedevents',
  'listallowedevents',
  'changerelayname',
  'changerelaydescription',
  'changerelayicon',
  'allowkind',
  'disallowkind',
  'listallowedkinds',
  'listdisallowedkinds',
  'blockip',
  'unblockip',
  'listblockedips',
];

bool _isAdmin(Session s, String pubkey) =>
    s.admins.contains(pubkey) || s.identity?.publicKey == pubkey;

/// Validates the NIP-98 Authorization header
/// (lib/http_authorization.dart) and that the signer is an
/// admin. The `u` tag must be this request's URL (path and
/// query included, in any of the relay's ws/http variants)
/// and `payload` the SHA-256 of the exact body, mandatory
/// in 86.
///
/// Order designed against flooding (external bench:
/// 8 connections with valid-id tokens and garbage signatures
/// claiming the admin pubkey forced ~427 Schnorr
/// verifications/s on the main thread and an honest REQ went
/// from 0.3 to 18 ms median): cheap checks first
/// (format/id/window/tags), then that the claimed pubkey is
/// an admin — a non-admin token never reaches the signature —
/// and the Schnorr verification goes to the isolate pool as
/// in EVENT/AUTH, with backpressure when the queue is full.
/// Returns the admin pubkey, or null, plus whether the
/// verification pool was saturated.
Future<({String? pubkey, bool saturated})> _authorize(
  Session session,
  HttpRequest req,
  List<int> body,
) async {
  final uri = req.uri;
  final pathQuery =
      '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
  final event = nip98EventWithoutSignature(
    header: req.headers.value('authorization'),
    method: req.method,
    urls: urlsNip98(
      req.headers.value('host') ?? '',
      pathQuery,
      session.publicUrl,
    ),
    body: body,
    now: DateTime.now().millisecondsSinceEpoch ~/ 1000,
  );
  if (event == null || !_isAdmin(session, event.pubkey)) {
    return (pubkey: null, saturated: false);
  }
  final signature = session.verificationPool.verify(
    event.pubkey,
    event.id,
    event.sig,
  );
  if (signature == null) return (pubkey: null, saturated: true);
  final result = await signature;
  return (
    pubkey: result == SignatureResult.valid ? event.pubkey : null,
    saturated: false,
  );
}

/// Handles one NIP-86 management request: reads the body under
/// the configured size cap (413 when it is exceeded), requires
/// a NIP-98 token signed by an admin (401 otherwise, 429 when
/// the signature-verification pool is saturated), then runs the
/// JSON-RPC method named in the body against the relay's
/// management state and answers `{"result": ..., "error": ...}`
/// as JSON. Unknown methods and bad parameters answer 400.
Future<void> handleRpc(Session session, HttpRequest req) async {
  void respond(int status, Object? result, String? error) {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'result': result, 'error': error}));
    // Client may already be gone: a broken-pipe close
    // must not surface as an unhandled error.
    req.response.close().ignore();
  }

  // Body cap BEFORE authenticating (the NIP-98 payload is
  // hashed over the body, so it must be read to authorize):
  // with no cap, an unauthenticated 32 MiB POST accumulated
  // whole in memory and only then got a 401 — measured with
  // the Python bench: 2,238 ms and relay RSS 259 -> 758 MB
  // (+499 MB per 32 MiB, the int list boxes every byte). A
  // legitimate RPC request (method + short params) fits
  // easily in the same maxMessage as the WS. With a declared
  // Content-Length it is rejected without reading a byte; in
  // chunked mode it is cut when it passes the cap.
  // Answering 413 while closing with the client still
  // sending the body resets the connection (on Windows the
  // client never reads the 413: HttpException connection
  // closed). The rest is drained and discarded with a cap
  // and a timeout before answering: the honest client that
  // overshot a little gets its 413, and the one sending
  // forever is cut at the drain cap.
  Future<void> reject413(Stream<List<int>> rest) async {
    var drained = 0;
    final drainCap = session.config.maxMessage * 4;
    try {
      await for (final chunk in rest.timeout(const Duration(seconds: 5))) {
        drained += chunk.length;
        if (drained > drainCap) break;
      }
    } catch (_) {
      // Timeout or client hung up: answer anyway.
    }
    respond(
      413,
      null,
      'error: body RPC supera ${session.config.maxMessage} bytes',
    );
  }

  if (req.contentLength > session.config.maxMessage) {
    await reject413(req);
    return;
  }
  final body = <int>[];
  var exceeded = false;
  var drained = 0;
  try {
    await for (final chunk in req.timeout(const Duration(seconds: 5))) {
      if (exceeded) {
        // Same bounded drain as reject413, without listening
        // to the stream again (it is single-subscription).
        drained += chunk.length;
        if (drained > session.config.maxMessage * 4) break;
        continue;
      }
      if (body.length + chunk.length > session.config.maxMessage) {
        exceeded = true;
        continue;
      }
      body.addAll(chunk);
    }
  } catch (_) {
    if (!exceeded) rethrow;
  }
  if (exceeded) {
    respond(
      413,
      null,
      'error: body RPC supera ${session.config.maxMessage} bytes',
    );
    return;
  }

  final authorization = await _authorize(session, req, body);
  if (authorization.saturated) {
    respond(429, null, 'rate-limited: cola de verificación llena, reintentá');
    return;
  }
  if (authorization.pubkey == null) {
    respond(401, null, 'unauthorized: se requiere NIP-98 de un admin');
    return;
  }
  dynamic request;
  try {
    request = boundedJsonDecode(utf8.decode(body));
  } catch (_) {
    respond(400, null, 'error: JSON inválido');
    return;
  }
  final method = request is Map ? request['method'] : null;
  final params = request is Map && request['params'] is List
      ? request['params'] as List
      : const [];
  String p(int i) => i < params.length ? '${params[i]}' : '';
  final g = session.management;
  try {
    final Object? result = switch (method) {
      'supportedmethods' => methods86,
      'banpubkey' => _addToList(
        g,
        'banpubkey',
        p(0),
        p(1),
        removeFrom: 'allowpubkey',
      ),
      'unbanpubkey' => _removeFromList(g, 'banpubkey', p(0)),
      'listbannedpubkeys' => g.listEntries('banpubkey', 'pubkey'),
      'allowpubkey' => _addToList(
        g,
        'allowpubkey',
        p(0),
        p(1),
        removeFrom: 'banpubkey',
      ),
      'unallowpubkey' => _removeFromList(g, 'allowpubkey', p(0)),
      'listallowedpubkeys' => g.listEntries('allowpubkey', 'pubkey'),
      'createrole' || 'editrole' => _role(session, params),
      'deleterole' => _deleteRole(g, p(0)),
      'assignrole' => _assign(session, p(0), p(1)),
      'unassignrole' => _assign(session, p(0), null),
      'listclaims' => g.claims(),
      'createclaim' => _claim(g, params),
      'deleteclaim' => _deleteClaim(g, p(0)),
      'listeventsneedingmoderation' => const [],
      'allowevent' => _addToList(
        g,
        'allowevent',
        p(0),
        p(1),
        removeFrom: 'banevent',
      ),
      'unallowevent' => _removeFromList(g, 'allowevent', p(0)),
      'banevent' => _banEvent(session, p(0), p(1)),
      'unbanevent' => _removeFromList(g, 'banevent', p(0)),
      'listbannedevents' => g.listEntries('banevent', 'id'),
      'listallowedevents' => g.listEntries('allowevent', 'id'),
      'changerelayname' => _info(g, 'name', p(0)),
      'changerelaydescription' => _info(g, 'description', p(0)),
      'changerelayicon' => _info(g, 'icon', p(0)),
      'allowkind' => _kind(g, 'allowkind', params, removeFrom: 'disallowkind'),
      'disallowkind' => _kind(
        g,
        'disallowkind',
        params,
        removeFrom: 'allowkind',
      ),
      'listallowedkinds' => [for (final k in g.keys('allowkind')) int.parse(k)],
      'listdisallowedkinds' => [
        for (final k in g.keys('disallowkind')) int.parse(k),
      ],
      'blockip' => _addToList(g, 'blockip', p(0), p(1)),
      'unblockip' => _removeFromList(g, 'blockip', p(0)),
      'listblockedips' => g.listEntries('blockip', 'ip'),
      _ => throw ArgumentError('método no soportado: $method'),
    };
    respond(200, result, null);
  } catch (e) {
    respond(400, null, 'error: $e');
  }
}

bool _addToList(
  dynamic g,
  String type,
  String key,
  String reason, {
  String? removeFrom,
}) {
  if (key.isEmpty) throw ArgumentError('falta clave');
  g.addToList(type, key, reason);
  if (removeFrom != null) g.removeFromList(removeFrom, key);
  return true;
}

bool _removeFromList(dynamic g, String type, String key) {
  g.removeFromList(type, key);
  return true;
}

bool _info(dynamic g, String key, String value) {
  g.setInfo(key, value);
  return true;
}

bool _kind(dynamic g, String type, List params, {String? removeFrom}) {
  final kind = params.isEmpty ? null : (params[0] as num?)?.toInt();
  if (kind == null || kind < 0 || kind > 65535) {
    throw ArgumentError('kind inválido');
  }
  return _addToList(g, type, '$kind', '', removeFrom: removeFrom);
}

bool _banEvent(Session session, String id, String reason) {
  _addToList(
    session.management,
    'banevent',
    id,
    reason,
    removeFrom: 'allowevent',
  );
  session.store.prepared.executePrepared(
    'DELETE FROM event_tags WHERE event_id = ?',
    [id],
  );
  session.store.prepared.executePrepared('DELETE FROM events WHERE id = ?', [
    id,
  ]);
  // If it was group moderation/metadata, the cached state
  // (and the hidden-groups one) is now stale.
  invalidateGroupCache(session);
  return true;
}

bool _role(Session session, List params) {
  String? s(int i) =>
      i < params.length && params[i] != null ? '${params[i]}' : null;
  int? n(int i) => i < params.length ? (params[i] as num?)?.toInt() : null;
  final id = s(0);
  if (id == null || id.isEmpty) throw ArgumentError('falta id de rol');
  session.management.saveRole(id, s(1), s(2), n(3), n(4));
  publishRole(session, id, s(1), s(2), n(3), n(4));
  return true;
}

bool _deleteRole(dynamic g, String id) {
  g.deleteRole(id);
  return true;
}

bool _assign(Session session, String pubkey, String? role) {
  final g = session.management;
  if (role != null && !g.roleExists(role)) {
    throw ArgumentError('rol inexistente');
  }
  g.assignRole(pubkey, role);
  publishMembers(session); // the role shows in the 13534 list
  return true;
}

bool _claim(dynamic g, List params) {
  var claim = params.isEmpty ? '' : '${params[0]}';
  if (claim.isEmpty) {
    final rnd = Random.secure();
    claim = List.generate(
      16,
      (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
  g.createClaim(claim);
  return true;
}

bool _deleteClaim(dynamic g, String claim) {
  g.deleteClaim(claim);
  return true;
}
