/// The relay's own limits (security/concurrency): without caps,
/// a single client blocks the whole isolate — measured with
/// an external bench: a 5,000-author filter took 2,596 ms to
/// build the SQL, a 200 KB event got in and was stored, and 30
/// subscriptions had no cap. They are declared in NIP-11
/// (`limitation`) and applied before the expensive work
/// (parsing giant JSON, verifying Schnorr, querying SQLite).
library;

import 'dart:convert';

import 'hex.dart';

/// Maximum size of an incoming WS message, in characters
/// (about bytes: UTF-8 never takes less than the code units).
/// Note: this cap looks at the already assembled message, so
/// the transport bounds the assembled bytes first at 3x this
/// value and does not negotiate permessage-deflate (see
/// ws_connection.dart): with compression, 65 KB on the wire
/// inflated to 64 MB before the cap, and fragmenting without
/// FIN accumulated without limit.
const maxMessage = 131072; // 128 KiB

/// WS fragments per assembled message. The byte cap is not
/// enough: an empty continuation adds 0 bytes but is kept as a
/// chunk in the assembler, so with no count cap a raw client
/// piled up memory without limit without ever completing the
/// message (and without going through the per-message rate
/// limit) — measured with an external bench:
/// 10 million empty continuations raised RSS from 294 to
/// 828 MiB with no cut. 4,096 fragments for a 128 KiB message
/// averages 32 bytes per fragment: no honest client fragments
/// that finely (those that fragment do it by KiB). Past the cap
/// the connection closes with 1008.
const maxMessageFragments = 4096;

/// Maximum JSON nesting depth of an incoming message. The
/// byte cap is not enough: 128 KiB fits about 60,000 levels
/// of `[[[[...]]]]` and `jsonDecode` materializes them as
/// 60,000 lists on the main thread — measured with
/// an external bench: about 30 ms of decode per
/// deep message (50-70 ms response over WS), so at the
/// allowed 20 messages/s a single connection burns about
/// 0.6 s of CPU per second and a few saturate the relay for
/// honest clients. No legitimate Nostr message goes past
/// about 4 levels (EVENT with tags, REQ with filters), so 64
/// is plenty. The same cap applies to JSON embedded in
/// `content` or in a tag, which travels as a string this
/// outer scan cannot see: a signed kind 0 with 50,000-level
/// content got through and the profile validator decoded it
/// whole on the main thread before rejecting it: about 19 ms
/// of decode per event against 0.004 ms for the bounded
/// rejection, and in an external bench (200
/// deep kind 0 events, 4 bursting connections) the median to
/// the last OK dropped from 5,476 to 2,828 ms and an honest
/// REQ mid-flood from 121 to 37 ms. That is why every decode
/// of client JSON goes through [boundedJsonDecode]. The check
/// is a linear scan that stops as soon as the cap is passed:
/// rejecting the attack costs reading 65 characters, and
/// scanning a typical honest message about 4 µs against about
/// 68 µs for its decode.
const maxJsonDepth = 64;

/// true if the JSON in [text] nests more than
/// [maxJsonDepth] levels of `[`/`{` outside strings
/// (brackets inside a string, escaped or not, do not count).
/// It does not validate the JSON: that is still `jsonDecode`;
/// this only bounds its cost before calling it. Stops as soon
/// as the cap is passed, without reading the rest.
bool jsonTooDeep(String text) {
  var depth = 0;
  var i = 0;
  final n = text.length;
  while (i < n) {
    final c = text.codeUnitAt(i);
    if (c == 0x22) {
      // Skip the string body with the native indexOf instead
      // of walking it code unit by code unit: most of a
      // message is string (ids, sig, content), and the walk
      // cost ~1.56 us on a typical EVENT and ~23.6 us at
      // 10 KB, against ~0.76 and ~8.1 us this way, AOT,
      // alternating rounds (external bench). A
      // quote closes the string iff an even number of
      // consecutive backslashes precedes it; an unterminated
      // string swallows the rest, as the walk did.
      final start = i + 1;
      var j = start;
      while (true) {
        final q = text.indexOf('"', j);
        if (q < 0) return false;
        var backslashes = 0;
        var k = q - 1;
        while (k >= start && text.codeUnitAt(k) == 0x5C) {
          backslashes++;
          k--;
        }
        if (backslashes.isEven) {
          i = q + 1;
          break;
        }
        j = q + 1;
      }
      continue;
    }
    if (c == 0x5B || c == 0x7B) {
      if (++depth > maxJsonDepth) return true;
    } else if (c == 0x5D || c == 0x7D) {
      if (depth > 0) depth--;
    }
    i++;
  }
  return false;
}

/// `jsonDecode` with the [maxJsonDepth] cap applied
/// first: if [text] nests deeper, it throws [FormatException]
/// without decoding, the same error as invalid JSON, so
/// validators that already catch the decode reject with their
/// usual reason. It is the only way to decode JSON a client
/// sends (content, tags, HTTP bodies): the outer message scan
/// cannot see JSON embedded in a string (see
/// [maxJsonDepth]).
dynamic boundedJsonDecode(String text) {
  if (jsonTooDeep(text)) {
    throw const FormatException('JSON anidado demasiado profundo');
  }
  return jsonDecode(text);
}

/// How far `created_at` may run ahead of the relay clock, in
/// seconds (NIP-11 `created_at_upper_limit`). Without a cap, a
/// note dated in the year 9999 stays first in every REQ
/// `created_at DESC` forever and, with a small `limit`, pushes
/// out honest recent notes, and a future replaceable/addressable
/// event blocks any later update from that author (the store
/// loses against the larger date) — measured with
/// an external bench: 20 future notes took 20/20 of a
/// REQ limit=20 with 20 honest ones seeded, and the future
/// kind 0 profile left the honest update as `duplicate` while
/// serving the future profile. 900 s absorbs an honest client's
/// skewed clock (NIP-59 already warns that some relays do not
/// serve future events: timestamps SHOULD be in the past) and
/// is rejected before hashing/verifying the signature. There is
/// no lower cap: syncing old history and the gift wrap's
/// backwards-randomized `created_at` are legitimate.
const maxCreatedAtLeadSeconds = 900;

/// Live subscriptions per connection.
const maxSubscriptions = 20;

/// Authenticated pubkeys (NIP-42) per connection. The challenge
/// never expires and is reused, so without a cap one connection
/// authenticates new keys at 20/s forever: measured with
/// an external bench, 40 distinct keys accepted on a
/// single connection in 99 ms. Each pubkey stays in the
/// connection's set and every REQ/COUNT/NEG-OPEN sorts and joins
/// it as the hidden-groups cache key and builds an
/// `IN (?, ...)` with 2 parameters per pubkey in the private
/// gate (sqlite_store.dart): memory and per-request cost grew
/// with the connection's age, without a ceiling. 16 is plenty
/// for a multi-account client (the norm is 1); going over is
/// rejected before verifying the signature, and re-authenticating
/// an already authenticated pubkey consumes no quota.
const maxAuthenticatedPerConnection = 16;

/// Maximum size of an authentication event (AUTH NIP-42
/// kind 22242 and token NIP-98 kind 27235): characters across
/// `content` and every tag element, number of tags and total
/// number of elements. The legitimate one carries empty content
/// and 2-3 short tags (relay/challenge, u/method/payload), but
/// without its own cap the whole maxMessage applied: measured
/// with an external bench, 10 connections x 40 AUTH of
/// 110 KB with the right challenge all authenticated and an
/// honest REQ waited 1,093 ms for its EOSE (drain 1,907 ms),
/// because each one paid serializing + SHA-256 of 110 KB on the
/// main thread (validateWithoutSignature) before looking at the
/// challenge, repeatable 20 times/s per connection x100 per IP.
/// The cap is checked before hashing and the scan stops as soon
/// as it is exceeded (a tag with 40,000 empty elements is not
/// walked whole either); 8,192 characters is plenty for a long
/// relay URL and keeps the hash at about 10 µs.
const maxAuthSize = 8192;

/// Maximum tags in an authentication event.
const maxTagsAuth = 32;

/// Maximum total tag elements in an authentication event.
const maxAuthTagElements = 128;

/// true if an authentication event exceeds [maxAuthSize] /
/// [maxTagsAuth] / [maxAuthTagElements] (see above).
bool authTooLarge(String content, List<List<String>> tags) {
  if (tags.length > maxTagsAuth || content.length > maxAuthSize) {
    return true;
  }
  var size = content.length;
  var elements = 0;
  for (final t in tags) {
    for (final v in t) {
      if (++elements > maxAuthTagElements) return true;
      size += v.length;
      if (size > maxAuthSize) return true;
    }
  }
  return false;
}

/// Live WS connections per IP and in total. The rate limit and
/// the subscription cap are per connection: without this cap
/// they multiply by opening connections (measured with the
/// Python bench: 250 connections from the same IP accepted in
/// 313 ms, i.e. 250 x 60 burst and 250 x 20 subscriptions that
/// broadcast walks for every event). 100 per IP leaves room for
/// NAT and for the broadcast bench (41 connections); 1,000 in
/// total bounds descriptors/memory even across many IPs.
/// Rejected with HTTP 429 before the WS upgrade.
const maxConnectionsPerIp = 100;

/// Maximum live WS connections in total.
const maxConnections = 1000;

/// Periodic WS ping: a dead connection without FIN (client that
/// vanished, network cut) kept its connection quota and its
/// subscriptions forever, and broadcast kept queueing events in
/// its output buffer — measured with the Python bench: a raw
/// subscribed, mute client was still connected at 8 s without
/// receiving a single ping, and nothing was ever going to cut
/// it. With a ping every 30 s, dart:io closes the one that does
/// not answer pong within the interval: the quota is freed and
/// broadcast stops walking its subscriptions. A live client
/// answers pong at protocol level even if the app is idle
/// (browser, dart:io), so 30 s kicks out no honest client.
/// Configurable via RELAY_PING_SEGUNDOS to measure it in the
/// bench without waiting 30 s.
const wsPingInterval = Duration(seconds: 30);

/// Rate limit of incoming WS control frames (ping/pong) per
/// connection. The message rate limit belongs to Session and only
/// looks at complete text messages: control frames are handled
/// in ws_connection.dart without going through it, and each ping
/// is answered with a pong written straight to the socket,
/// outside the bounded output queue. Measured with
/// an external bench: a single connection sent 200,000
/// pipelined pings and received 200,000 pongs in 3.41 s
/// (58,670/s) with no cut at all — frame-by-frame parsing and
/// one write per pong on the main thread, against the
/// 20 messages/s a text client is allowed; and if the flooder
/// does not read the pongs, they pile up in the socket buffer
/// without output_queue.dart's cap. An honest client sends ping
/// every few seconds at most (keepalive) and pong only in reply
/// to the relay's ping (every [wsPingInterval]): burst 20 +
/// 10/s is plenty, and going over closes with 1008 instead of
/// silently dropping, because continuing to parse the flooder's
/// frames is exactly the cost to cut.
const wsControlBurst = 20;

/// Sustained WS control frames per second per connection.
const wsControlPerSecond = 10;

/// Maximum HTTP idle before cutting the connection (slowloris):
/// the connection cap is WS-only, after the upgrade, so a TCP
/// connection that sends half an HTTP header and goes quiet
/// never reaches the handler, counts towards no cap and holds a
/// descriptor — measured with an external bench:
/// 300 half-open sockets in about 1 s, all 300 still open at
/// 8 s. dart:io only cuts them via `HttpServer.idleTimeout`
/// (default 120 s, and the idle-marked connection drops only on
/// the second tick: up to 240 s of life; dripping bytes does not
/// clear the mark, only completing a request does). With no
/// count cap in the HttpServer API, shortening the idle is what
/// bounds the window: at 15 s the slowloris drops at 15-30 s.
/// Honest keep-alive (NIP-11 GET, NIP-86 RPC) reuses within
/// seconds or reconnects; the upgraded WS is a detached socket
/// and this timeout does not touch it (its life is ruled by the
/// ping). Configurable via RELAY_HTTP_IDLE_SEGUNDOS to measure
/// it in the bench.
const httpIdleInterval = Duration(seconds: 15);

/// Maximum echo of client text in a rejection reply. Unbounded,
/// an id/subId/type/filter key of about 100 KB (it fits in
/// maxMessage) came back whole in the OK/CLOSED/NOTICE/NEG-ERR:
/// measured with an external bench, each rejection returned
/// about 100 KB and a burst of 50 within the rate limit, 5 MB
/// of output with text the client chooses, storing nothing. A
/// valid id is 64 long and a valid subId at most 64, so
/// truncating the echo to 64 touches no honest client; a
/// rejection reason is bounded to 512 in Session.send as a
/// safety net (some validators quote a tag value in the reason).
const maxEchoId = 64;

/// Maximum echo of a rejection reason / control text.
const maxEchoControl = 512;

/// [value] truncated to [maximum] runes to echo it back. By
/// runes and not code units: cutting a surrogate pair in half
/// would leave a lone surrogate in the output JSON.
String boundedEcho(String value, [int maximum = maxEchoId]) =>
    value.length <= maximum
        ? value
        : String.fromCharCodes(value.runes.take(maximum));

/// Filters per REQ message.
const maxFilters = 10;

/// Total values per filter (ids + authors + kinds + `#x` tags):
/// each value is a SQL parameter and an OR condition.
const maxFilterValues = 1000;

/// Maximum rows per filter in a REQ, whatever the client asks
/// (without `limit` too: returning 30,000 rows cost about
/// 187 ms).
const maxLimit = 1000;

/// Tags per event: each one-letter tag is indexed in event_tags.
const maxTags = 2000;

/// Maximum queue of Schnorr verifications waiting for a free
/// isolate (verification_pool.dart). Signatures are verified in
/// parallel off the main thread; without a cap, a flood that
/// passes the per-connection rate limit (many connections)
/// would pile up work and memory without limit and everyone's
/// latency would grow with the queue. With the queue full the
/// EVENT is rejected at once with `rate-limited` (backpressure),
/// without verifying or storing. 512 jobs are under 1 s of wait
/// with the pool saturated and plenty for the bench burst (200).
/// Configurable via RELAY_COLA_VERIFICACION.
const maxVerificationQueue = 512;

/// Maximum REQ read queries waiting for a free reader
/// isolate (reader_pool.dart). With the queue full the
/// query runs on the main isolate instead, as before the
/// pool: backpressure without rejecting the REQ. 32
/// waiting latest_500 replies are already ~2 s of reader
/// work at the marcas bench pace; more would only grow
/// latency and the filters retained per job.
const maxReaderQueue = 32;

/// Maximum jobs in the session's EVENT processing chain
/// (Session.enqueueEvent), waiting plus in flight. The normal
/// path already enters bounded by the pool
/// (maxVerificationQueue), but an exact duplicate already stored
/// skips the pool — its signature already verified on entry —
/// and entered the chain directly with no cap: flooding expensive
/// duplicates (1,500 tags, 67 KB) from 20 connections at the pace
/// the rate limit lets through left a backlog of 4,031 events
/// and the honest OK at 19.5 s (external bench);
/// the backlog — work and events held in memory — grew without a
/// ceiling while the flood lasted. With the cap, the excess is
/// rejected at once with `rate-limited` (the duplicate is already
/// stored: retrying later answers `duplicate`), and it may only
/// occupy half the chain: the other half stays reserved for new
/// events. 1,024 sits above the pool queue (512 + workers), so
/// the normal path never touches it unless a larger verification
/// queue is configured.
const maxEventChain = 1024;

/// Maximum output queue per connection, in bytes queued without
/// delivery to the socket (output_queue.dart). Without a cap, a
/// client that subscribes and stops reading piled up everything
/// broadcast in dart:io's buffer: measured with
/// an external bench, 150 ephemeral 90 KB events
/// broadcast x20 subscriptions to the slow one (257 MB) raised
/// the relay RSS from 278 to 556 MB, and ephemeral events are
/// not even stored — the growth had no ceiling. With the queue
/// bounded, exceeding the cap discards what is queued and cuts
/// that connection (slow-consumer policy); a large REQ from a
/// client that does read is not cut: the handler sends in
/// batches waiting for drain. Real UTF-8 bytes are counted (the
/// queue enqueues bytes, output_queue.dart), not characters: with
/// String.length, CJK content piled up about 3x the cap before
/// the cut (external bench). 16 MiB is plenty for a
/// broadcast burst (a maximum event x20 subs = 2.5 MiB) and
/// bounds each slow connection to about 16 MiB + the socket's
/// internal buffer (about 2.6 MB measured). It is the default of
/// the `[cache]` output_queue_mb in relay.toml
/// (relay_config.dart); RELAY_COLA_SALIDA_BYTES overrides it
/// explicitly if configured.
const maxOutputQueueBytes = 16 * 1024 * 1024;

/// Pending (unused) NIP-43 invite claims in total. Asking for
/// kind 28935 by REQ mints a claim: without a cap, measured with
/// an external bench, 20 anonymous connections minted
/// 500 distinct claims in 0.83 s (600 Schnorr signatures/s on
/// the main thread, an honest REQ at 23.4 ms median) and each
/// claim stays as a permanent SQLite row until someone uses it
/// in a 28934 join: the table grew without a ceiling and the
/// invite invited nobody in particular. Now each connection has
/// at most one live invite (repeating the REQ reuses the same
/// signed event, no new row or signature) and the pending total
/// is bounded here: rotating connections hits the ceiling and
/// minting stops (the admin still creates claims via NIP-86
/// createclaim, which does not go through this cap).
/// Configurable via RELAY_MAX_CLAIMS_PENDIENTES.
const maxPendingClaims = 1000;

/// Negentropy (NIP-77) records retained in total per connection,
/// summing all its live sessions. The per-reconciliation cap
/// (50,000, neg_handler.dart) and the sessions-per-connection cap
/// (maxSubscriptions) did not bound the product: measured with
/// an external bench seeding 50,000 kind 1, one
/// connection opened 20 NEG-OPEN with the same broad filter and
/// RSS rose from 304 to 413 MiB (+109 MiB for 1,000,000 retained
/// records: object + 32-byte Uint8List per record), and a second
/// connection another +115 MiB — server-side amplification,
/// because each session copies the whole set from the database,
/// not bytes the client sends. 50,000 in total leaves the largest
/// legitimate sync of one session intact and allows several small
/// sessions adding up to that; replacing a session frees its
/// records before counting. Configurable via
/// RELAY_MAX_REGISTROS_NEG.
const maxNegRecordsPerConnection = 50000;

/// Expired events (NIP-40) one query physically purges from
/// SQLite at most. Queries filter expiration in SQL, so an
/// expired event is never served while it waits for its
/// batch; opening the database still purges everything.
const expiredPurgeBatch = 100;

/// Per-connection rate limit (token bucket): initial burst and
/// sustained refill of messages/s. Without a cap, measured with
/// the Python bench: one connection sent 300 EVENT in 0.97 s
/// (309 Schnorr verifications/s on the single isolate) and a
/// normal user waited 926 ms for their OK behind the flood. A
/// burst of 60 + 20/s is plenty for a human client (the
/// 10-user benchmark sends about 20 messages per connection)
/// and cuts abuse before parsing JSON or verifying signatures.
const messageBurst = 60;

/// Sustained messages per second per connection.
const messagesPerSecond = 20;

/// HTTP rate limit per IP (NIP-11 info and NIP-86 RPC, not the
/// WS upgrade: that already has a per-IP connection cap and an
/// honest client may reconnect in a burst). The message rate
/// limit is per WS connection, so HTTP was left uncapped and
/// competes for the same main thread: measured with
/// an external bench, 8 keep-alive connections made
/// 4,084 GET/s of the info and an honest REQ went from 0.36 to
/// 2.35 ms median; with an external bench, RPC POSTs
/// without valid auth forced 276 Schnorr verifications/s in the
/// pool and the honest REQ from 0.7 to 4.5 ms. An honest client
/// asks for the info once per session and RPC is admin-only:
/// burst 60 + 20/s per IP is plenty even behind NAT, and the
/// excess is rejected 429 before reading the body, hashing or
/// encoding JSON.
const httpBurstPerIp = 60;

/// Sustained HTTP requests per second per IP.
const httpPerIpPerSecond = 20;

/// Rate limit of WS upgrades per IP and in total. The connection
/// cap is about concurrent ones, not pace, and the upgrade does
/// not go through the HTTP rate limit: connecting, waiting for
/// the 101 and closing frees the quota at once, so a single IP
/// forced handshakes without a ceiling (HTTP parsing + SHA-1 of
/// the accept + session registration + output pump + ping timer
/// per connection) on the main thread — measured with
/// an external bench: 2,036 handshakes/s from one IP and
/// an honest REQ from 0.35 to 2.43 ms median. The per-IP burst
/// (120) exceeds the per-IP concurrent quota (100): filling the
/// quota at once still works, with 20 to spare for reconnects;
/// the sustained 20/s is plenty to reconnect after an outage
/// even behind NAT. The global bucket bounds the same churn
/// rotating IPs (in IPv6 a /64 gives millions, each with its own
/// burst): burst 1,000 = the total connection quota, so a mass
/// reconnect after restarting the relay gets in at once, and a
/// sustained 100/s bounds the main thread's handshake work
/// wherever it comes from. Rejected with HTTP 429 before
/// reserving quota or upgrading. The per-IP bucket is
/// configurable via RELAY_RAFAGA_UPGRADE /
/// RELAY_UPGRADES_POR_SEGUNDO; the global bucket via
/// [limits] total_upgrade_burst / total_upgrades_per_second
/// in relay.toml (or RELAY_TOTAL_UPGRADE_BURST /
/// RELAY_TOTAL_UPGRADES_PER_SECOND), defaults below.
const upgradeBurstPerIp = 120;

/// Sustained WS upgrades per second per IP.
const upgradesPerIpPerSecond = 20;

/// Default global WS upgrade burst (relay.toml
/// [limits] total_upgrade_burst overrides it).
const totalUpgradeBurst = 1000;

/// Default sustained WS upgrades per second in total
/// (relay.toml [limits] total_upgrades_per_second
/// overrides it).
const totalUpgradesPerSecond = 100;

/// Token bucket with an injectable clock so it can be tested
/// without waiting for real time.
class TokenBucket {
  /// Creates a bucket with [burst] burst tokens refilling at
  /// [perSecond] per second; [nowMs] injects the clock.
  TokenBucket(
      {this.burst = messageBurst,
      this.perSecond = messagesPerSecond,
      int Function()? nowMs})
      : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
        _tokens = burst.toDouble() {
    _lastMs = _nowMs();
  }

  /// Burst size: maximum tokens held.
  final int burst;

  /// Refill rate, tokens per second.
  final int perSecond;
  final int Function() _nowMs;
  double _tokens;
  late int _lastMs;

  /// true if the message gets in (consumes one token); false if
  /// the connection is flooding and it must be rejected without
  /// processing.
  bool allow() {
    final now = _nowMs();
    final refill = (now - _lastMs) * perSecond / 1000;
    if (refill > 0) {
      _tokens = (_tokens + refill).clamp(0, burst.toDouble());
      _lastMs = now;
    }
    if (_tokens < 1) return false;
    _tokens -= 1;
    return true;
  }
}

/// The `rate-limited` notice is capped too: at most one per
/// second per connection. Without it, rejecting cost almost as
/// much as processing: measured with the Python bench, 20,000
/// flooded messages generated 19,929 NOTICE (jsonEncode + send
/// for each), and a client that does not read piles that text up
/// without limit in the WebSocket output buffer. The honest
/// client finds out just the same from the first notice; the
/// rest is silently dropped.
const rateLimitNoticeEveryMs = 1000;

/// The notice text already encoded: it is constant, JSON is not
/// re-encoded for every rejected message.
const rateLimitNoticeText = '["NOTICE","rate-limited: máximo '
    '$messagesPerSecond mensajes/s por conexión '
    '(ráfaga $messageBurst)"]';

/// Notice limiter with an injectable clock for testing.
class LimitedNotice {
  /// Creates the limiter; [nowMs] injects the clock.
  LimitedNotice({int Function()? nowMs})
      : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);
  final int Function() _nowMs;
  int? _lastMs;

  /// true if it is time to warn (and records the warning); false
  /// if the last warning was less than [rateLimitNoticeEveryMs] ago.
  bool shouldWarn() {
    final now = _nowMs();
    if (_lastMs != null && now - _lastMs! < rateLimitNoticeEveryMs) {
      return false;
    }
    _lastMs = now;
    return true;
  }
}

/// Is [key] `#<one letter a-zA-Z>`? Without RegExp (see above).
bool _isLetterTag(String key) {
  if (key.length != 2 || key.codeUnitAt(0) != 0x23) return false;
  final c = key.codeUnitAt(1);
  return (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A);
}

/// null if the raw filter is acceptable; the reason if not. Also
/// validates types: a mistyped filter (`kinds: ["x"]`) used to
/// blow up in Filter's getters instead of answering CLOSED.
String? invalidFilterReason(Map<dynamic, dynamic> raw,
    [int maxValues = maxFilterValues]) {
  // No RegExp per filter: this runs for every REQ/COUNT on
  // the main thread and a filter can carry 1,000 hex64
  // values (see hex.dart, isLowercaseHex).
  var values = 0;
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key == 'ids' ||
        key == 'authors' ||
        (key is String && key.startsWith('#'))) {
      // NIP-01: the tag filter is #<one letter a-zA-Z>; another #xx
      // is not silently ignored (it would match everything).
      if (key is String && key.startsWith('#') && !_isLetterTag(key)) {
        return 'unsupported: filtro ${boundedEcho(key)} no es #<una letra>';
      }
      if (value is! List || value.any((v) => v is! String)) {
        return 'error: filtro $key debe ser lista de strings';
      }
      // NIP-01: ids, authors, #e and #p MUST be exact lowercase
      // hex64; prefixes are not conformant.
      if ((key == 'ids' || key == 'authors' || key == '#e' || key == '#p') &&
          value.any((v) => !isLowercaseHex(v as String, 64))) {
        return 'error: filtro $key debe contener hex de 64 exacto';
      }
      values += value.length;
    } else if (key == 'kinds') {
      if (value is! List || value.any((v) => v is! int || v < 0 || v > 65535)) {
        return 'error: filtro kinds debe ser lista de enteros 0..65535';
      }
      values += value.length;
    } else if (key == 'search') {
      if (value is! String) return 'error: filtro search debe ser string';
      if (value.length > 256) {
        return 'error: filtro search de ${value.length} caracteres, máximo 256';
      }
    } else if (key == 'since' || key == 'until' || key == 'limit') {
      if (value is! int || (key == 'limit' && value < 0)) {
        return 'error: filtro $key debe ser entero'
            '${key == 'limit' ? ' >= 0' : ''}';
      }
    }
    // Unknown keys are ignored (NIP-01).
  }
  if (values > maxValues) {
    return 'error: filtro con $values values, máximo $maxValues';
  }
  return null;
}
