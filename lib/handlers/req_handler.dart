/// Handler for the REQ message (NIP-01): registers the
/// subscription, replies with the stored matching EVENTs and
/// finishes with EOSE carrying the NIP-67 completeness hints.
/// Private kinds (direct messages, gift wraps, app data,
/// drafts, remote signing, wallet) require prior AUTH, and
/// private or hidden NIP-29 groups are not served to
/// non-members.
library;

import '../ws_connection.dart';
import 'dart:math';
import 'dart:typed_data';

import '../access.dart';
import '../broadcast.dart';
import '../filter.dart';
import '../hidden_groups.dart';
import '../limits.dart';
import '../session.dart';

/// Handles one REQ message from a client.
///
/// [message] is the decoded client message: a subscription id
/// string followed by one or more filter objects. A malformed
/// REQ is rejected with CLOSED (and any previous subscription
/// with the same id is dropped, since a new REQ replaces it);
/// a REQ without a subscription id gets a NOTICE instead. The
/// configured limits on filters per REQ, values per filter and
/// subscriptions per connection are enforced. Filters asking
/// for private kinds (4, 1059/21059, 78/30078, 31234/1234/
/// 10013, 24133, 23194-23197) without an authenticated identity
/// are rejected with an `auth-required:` CLOSED after emitting
/// an AUTH challenge when nothing public was asked for; a
/// filter mixing public and private kinds is served its
/// public part and gets the NIP-67 `auth` hint instead. A
/// broad filter with no kinds is served its public part
/// silently: no unsolicited AUTH challenge, which auditors
/// (nostr.watch) read as an auth-required relay and then
/// skip every other suite. Stored matches are streamed in batches
/// with backpressure, abandoning the reply if the client
/// closes or replaces the subscription midway, and EOSE
/// carries the NIP-67 hints (`more` or `auth`) when there
/// is something to warn about; a complete result sends
/// the plain two-element EOSE.
/// Asking for kind 28935 also yields one ephemeral NIP-43
/// invite signed by the relay, bounded per connection and
/// globally.
Future<void> handleReq(
  Session session,
  WsConnection ws,
  List<dynamic> message,
) async {
  // NIP-01: CLOSED is a MUST when rejecting a REQ (with the
  // subId when given); and a new REQ with the same id replaces
  // the old one, so on rejection the previous subscription is
  // dropped too.
  void reject(String subId, String reason) {
    session.removeSubscription(ws, subId);
    session.send(ws, ['CLOSED', boundedEcho(subId), reason]);
  }

  if (message.length < 2 || message[1] is! String) {
    session.send(ws, ['NOTICE', 'error: REQ sin subscription id']);
    return;
  }
  final subId = message[1] as String;
  if (message.length < 3 ||
      subId.isEmpty ||
      subId.length > 64 ||
      message.sublist(2).any((f) => f is! Map)) {
    reject(subId, 'error: REQ inválido');
    return;
  }
  final rawFilters = message.sublist(2);
  if (rawFilters.length > session.config.maxFilters) {
    reject(subId, 'error: ${session.config.maxFilters} filtros máximo por REQ');
    return;
  }
  for (final f in rawFilters) {
    final reason = invalidFilterReason(
      f as Map,
      session.config.maxFilterValues,
    );
    if (reason != null) {
      reject(subId, reason);
      return;
    }
  }
  final subs = session.clients[ws];
  if (subs != null &&
      !subs.containsKey(subId) &&
      subs.length >= session.config.maxSubscriptions) {
    reject(
      subId,
      'error: ${session.config.maxSubscriptions} suscripciones máximo por conexión',
    );
    return;
  }
  // No copies of the same filter: each one would pay its own
  // SELECT and stay retained in the subscription (see
  // filter.dart).
  final filters = Filter.withoutDuplicates([
    for (final f in message.sublist(2))
      Filter((f as Map).cast<String, dynamic>()),
  ]);
  // NIP-04/17/59/78/37/46/47 + 42: asking for legacy DMs
  // (kind 4), gift wraps (1059/21059), app data (78/30078),
  // drafts (31234/1234/10013), remote signing (24133) or wallet
  // events (23194/23195/23196/23197) unauthenticated requires
  // AUTH first (recipient/owner only).
  const privateKinds = {
    4,
    1059,
    21059,
    78,
    30078,
    31234,
    1234,
    10013,
    24133,
    23194,
    23195,
    23196,
    23197,
  };
  // [server] private = false (--dev): private kinds are
  // served without AUTH, like public ones.
  final asksPrivate =
      session.config.privateEvents &&
      filters.any((f) => f.kinds?.any(privateKinds.contains) ?? false);
  final asksPublic = filters.any(
    (f) => f.kinds == null || f.kinds!.any((k) => !privateKinds.contains(k)),
  );
  if (asksPrivate &&
      !asksPublic &&
      (session.authenticated[ws]?.isEmpty ?? true)) {
    session.issueChallenge(ws);
    reject(
      subId,
      'auth-required: kind 4/1059/21059/78/30078/31234/1234/10013/24133/23194/23195/23196/23197 '
      'solo para su '
      'destinatario/dueño autenticado',
    );
    return;
  }
  session.putSubscription(ws, subId, filters);
  final authenticated = session.authenticated[ws] ?? const <String>{};
  // NIP-29: a private/hidden group is not served to non-members.
  final hidden = hiddenGroups(session, authenticated);
  // Two ways to fetch the stored matches. When the total
  // limit bounds the worst case (limit x max message within
  // four times the connection's output queue budget), ids
  // and JSON bytes come in ONE query (queryBytesWithMore):
  // the ids-then-bytes path paid a second indexed fetch per
  // batch, ~769 us against ~441 for latest_100 and ~2,472
  // against ~1,124 for latest_500 in process
  // (external bench). The four-times bound caps the
  // transient materialization of that one synchronous
  // query (64 MiB with the defaults, covering limit=500);
  // what stays RETAINED while a slow client drains is
  // trimmed right after the query to the queue budget left
  // by other single-query replies in flight on the
  // connection, and the trimmed tail keeps only its ids,
  // fetched in batches when sending exactly as the large
  // path does. Larger results keep ids first
  // (queryIdsWithMore) and fetch the JSON texts in batches
  // when sending; the whole result is never retained (a
  // REQ with limit=1000 of 90 KB events retained ~90 MB
  // while the client was not reading, see
  // an external bench).
  final totalLimit = filters.fold(0, (sum, f) {
    final limit = f.limit;
    return sum +
        (limit == null || limit > session.config.maxLimit
            ? session.config.maxLimit
            : limit < 0
            ? 0
            : limit);
  });
  final byteBudget = totalLimit * session.config.maxMessage;
  final inFlight = session.reqBytesInFlight[ws] ?? 0;
  final retainedCap = session.outputQueueCap - inFlight;
  final singleQuery =
      totalLimit > 0 &&
      retainedCap > 0 &&
      byteBudget <= 4 * session.outputQueueCap;
  // Bytes this reply may keep fetched-but-unsent: the
  // worst case when it fits the free budget, else the
  // whole free budget (the prefetched tail past it is
  // trimmed to ids below).
  final reserved = singleQuery
      ? (byteBudget < retainedCap ? byteBudget : retainedCap)
      : 0;
  if (singleQuery) {
    session.reqBytesInFlight[ws] = inFlight + reserved;
  }
  try {
    // Ids for the batched fetch: the whole reply on the
    // large path, only the trimmed tail on the single-query
    // path, and null when the single-query reply fits the
    // retained budget whole (nothing is fetched by id then,
    // so building the id list would be a wasted pass over
    // every event of every REQ: ids + prefetched copy cost
    // ~8.4 us of a limit-500 reply in process, external
    // bench). [totalEvents] is the reply size either way,
    // for the `more` hint fallback.
    List<String>? ids;
    final int totalEvents;
    final bool? hasMore;
    // Prefetched (id, bytes) pairs on the single-query path:
    // the reply list itself when it fits whole (shared with
    // the hot cache, never mutated here; revalidation after
    // a drain wait tracks dropped indexes instead of nulling
    // entries), or a prefix copy when the real bytes pass
    // the retained budget, so the trimmed tail's bytes are
    // not pinned while a slow client drains and its ids are
    // fetched in batches like the large path (so it is also
    // revalidated late: deleted or expired meanwhile, it
    // drops). Null on the batched path.
    List<({String id, Uint8List bytes})>? prefetched;
    var trimmedFrom = 0;
    if (singleQuery) {
      // Hot-cache hit or small reply: main isolate. Cold
      // larger reply: a reader isolate when the pool can
      // take it, so concurrent REQs assemble their JSON
      // in parallel instead of serializing here
      // (reader_pool.dart, session.reqQueryBytes).
      final r = await session.reqQueryBytes(
        filters,
        totalLimit: totalLimit,
        asker: ws,
        authenticated: authenticated,
        hideGroups: hidden.messages,
        hideGroupMetadata: hidden.metadata,
      );
      hasMore = r.hasMore;
      totalEvents = r.events.length;
      var keptBytes = 0;
      trimmedFrom = r.events.length;
      for (var i = 0; i < r.events.length; i++) {
        keptBytes += r.events[i].bytes.length;
        if (keptBytes > reserved) {
          trimmedFrom = i;
          break;
        }
      }
      if (trimmedFrom < r.events.length) {
        prefetched = [for (var i = 0; i < trimmedFrom; i++) r.events[i]];
        ids = [
          for (var i = trimmedFrom; i < r.events.length; i++) r.events[i].id,
        ];
      } else {
        prefetched = r.events;
      }
      // The reader query awaited: the client may have
      // closed or replaced this subscription meanwhile,
      // and its reply must not be sent under the new one.
      if (!identical(session.clients[ws]?[subId], filters)) return;
    } else {
      final r = session.store.queryIdsWithMore(
        filters,
        authenticated: authenticated,
        hideGroups: hidden.messages,
        hideGroupMetadata: hidden.metadata,
      );
      ids = r.ids;
      totalEvents = r.ids.length;
      hasMore = r.hasMore;
    }
    // Byte prefix built once: events arrive as UTF-8 bytes from
    // SQLite (bytesByIds) and prefix+bytes+']' is assembled
    // without materializing or re-encoding each event's JSON.
    final prefix = subscriptionEventPrefix(subId);
    // NIP-67 completeness hint: more if something stayed unsent
    // (own cap or limit), auth if there are hidden 1059s that
    // could be seen once authenticated, finish if everything was
    // sent. queryIdsWithMore knows from the limit+1 row without
    // counting every match; the exact COUNT(*) only runs when
    // hasMore is null (overlap between filters or limit: 0).
    final hints = <String>[];
    // The exact count only runs when hasMore is null; a
    // cache miss under contention scans on a reader
    // isolate instead of serializing here
    // (session.reqCount).
    if (hasMore ??
        await session.reqCount(
              filters,
              asker: ws,
              authenticated: authenticated,
              hideGroups: hidden.messages,
              hideGroupMetadata: hidden.metadata,
            ) >
            totalEvents) {
      hints.add('more');
    }
    // The count may have awaited: a replaced or closed
    // subscription must not be answered under the new one.
    if (!identical(session.clients[ws]?[subId], filters)) return;
    // Only on explicit private interest (below): a broad or
    // public-only REQ does not even pay the existence check,
    // and it is a LIMIT 1 existence check, not collecting
    // recipients and recounting (see hasAuthHidden: ~134
    // ms/REQ with 20,000 wraps).
    // The `auth` hint (and its AUTH challenge) only goes to a
    // client that explicitly asked for private kinds or for a
    // specific group (#h): a broad anonymous REQ gets its
    // public part with no unsolicited challenge. NIP-67 makes
    // the hint optional and its absence non-definitive, while
    // an AUTH message on a public REQ is read by auditors
    // (nostr.watch) as an auth-required relay.
    final explicitAuthInterest =
        asksPrivate || filters.any((f) => f.tagFilters.containsKey('h'));
    final needsAuth =
        authenticated.isEmpty &&
        explicitAuthInterest &&
        (asksPrivate ||
            session.store.hasAuthHidden(
              filters,
              hideGroups: hidden.messages,
              hideGroupMetadata: hidden.metadata,
            ));
    if (needsAuth) hints.add('auth');
    // No `finish` hint: NIP-67 makes the third element
    // optional and its absence non-definitive, and strict
    // parsers that only know NIP-01 reject a three-element
    // EOSE as malformed (nostr.watch auditor, 2026-12-17).
    // The complete case is the common one, so it sends the
    // plain two-element EOSE every client parses; `more`
    // and `auth` stay, because they warn about something
    // the client would otherwise not know.
    // Batched sending with backpressure (output_queue.dart): a REQ
    // can return 10 filters x 1,000 events and queueing it all at
    // once would make a client that does read look like a slow
    // consumer. Each batch is fetched from SQLite, sent, and the
    // queue is awaited to drain before fetching the next: what is
    // retained is one batch + the bounded queue, not the whole
    // result. The batch targets cap/8 bytes and adapts to the
    // previous batch's real bytes (without asking for the size in
    // the id query, which broke the index-only scan): it starts
    // with as many ids as fit the batch even if all were maximum
    // events — with a small queue cap, starting at 32 saturated
    // and cut off the honest client (test/limits_test.dart,
    // large REQ). If the client closes or replaces the
    // subscription meanwhile, the reply is abandoned.
    bool stillLive() => identical(session.clients[ws]?[subId], filters);
    final batchTarget = session.outputQueueCap ~/ 8;
    // Batched fetch by id: the whole reply on the large
    // path, only the trimmed suffix on the single-query
    // path. False when the subscription died during a
    // drain wait and the reply is abandoned.
    Future<bool> sendBatched(List<String> batchIds) async {
      var from = 0;
      var count = (batchTarget ~/ session.config.maxMessage).clamp(1, 32);
      while (from < batchIds.length) {
        final to = from + count > batchIds.length
            ? batchIds.length
            : from + count;
        // A large batch under contention is fetched on a
        // reader isolate (session.reqBytesByIds); the
        // subscription may have died while it ran.
        final texts = await session.reqBytesByIds(
          batchIds.sublist(from, to),
          asker: ws,
        );
        if (!stillLive()) return false;
        var bytes = 0;
        for (var i = from; i < to; i++) {
          final text = texts[batchIds[i]];
          if (text != null) {
            // Live delivery may have beaten the history
            // reply to this event (Session.markDelivered).
            if (session.markDelivered((
              ws: ws,
              subId: subId,
              filters: filters,
            ), batchIds[i])) {
              continue;
            }
            bytes += text.length;
            session.sendFramed(ws, assembleEventFrame(prefix, text));
          }
        }
        from = to;
        if (bytes > 0) {
          count = (count * batchTarget ~/ bytes).clamp(1, 1000);
        }
        if (from < batchIds.length) {
          await session.waitForDrain(ws);
          if (!stillLive()) return false;
        }
      }
      return true;
    }

    if (prefetched != null) {
      // Single-query reply: send in batchTarget-sized chunks
      // with the same drain waits; after a wait, revalidate
      // the unsent tail so an event deleted or expired while
      // the client was slow is dropped, exactly as the
      // batched path drops it by fetching late. The reply
      // list is never mutated (it may be the hot cache's
      // own): dropped indexes collect in [dropped], created
      // only when a revalidation actually drops something.
      var from = 0;
      Set<int>? dropped;
      while (from < prefetched.length) {
        var bytes = 0;
        while (from < prefetched.length && bytes < batchTarget) {
          final entry = prefetched[from];
          final skip =
              (dropped?.contains(from) ?? false) ||
              // Live delivery may have beaten the history
              // reply to this event (Session.markDelivered).
              session.markDelivered((
                ws: ws,
                subId: subId,
                filters: filters,
              ), entry.id);
          from++;
          if (!skip) {
            bytes += entry.bytes.length;
            session.sendFramed(ws, assembleEventFrame(prefix, entry.bytes));
          }
        }
        if (from < prefetched.length) {
          await session.waitForDrain(ws);
          if (!stillLive()) return;
          final live = await session.reqLiveIds([
            for (var i = from; i < prefetched.length; i++)
              if (!(dropped?.contains(i) ?? false)) prefetched[i].id,
          ], asker: ws);
          if (!stillLive()) return;
          for (var i = from; i < prefetched.length; i++) {
            if (!live.contains(prefetched[i].id)) {
              (dropped ??= <int>{}).add(i);
            }
          }
        }
      }
      // Trimmed suffix (real bytes past the retained
      // budget): fetched late in batches, as above.
      if (ids != null && !await sendBatched(ids)) {
        return;
      }
    } else if (!await sendBatched(ids!)) {
      return;
    }
    if (!stillLive()) return;
    // NIP-43: asking for 28935 generates an ephemeral invite
    // signed by the relay, only for whoever asked. Bounded (see
    // limits.dart): one live per connection — repeating the REQ
    // reuses the same event, with no new claims row or signature
    // — and a global ceiling of pending claims; without an
    // identity the claim is not created (before, the orphan row
    // stayed with no invite).
    if (filters.any((f) => f.kinds?.contains(28935) ?? false)) {
      final previous = session.invites[ws];
      final previousClaim = previous?.tags
          .where((t) => t.length >= 2 && t[0] == 'claim')
          .map((t) => t[1])
          .firstOrNull;
      if (previous != null &&
          previousClaim != null &&
          session.management.isValidClaim(previousClaim)) {
        session.send(ws, ['EVENT', subId, previous.toJson()]);
      } else if (session.identity != null &&
          session.management.claimCount() < session.pendingClaimsCap) {
        // Classic: mint and store the claim here. WS
        // worker: ask the main isolate to mint one
        // (session.nextClaim), never a write from here.
        final provider = session.nextClaim;
        final String? claim;
        if (provider != null) {
          claim = await provider();
        } else {
          final rnd = Random.secure();
          claim = List.generate(
            16,
            (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
          session.management.createClaim(claim);
        }
        final inv = claim == null ? null : invite(session, claim);
        if (inv != null) {
          session.invites[ws] = inv;
          session.send(ws, ['EVENT', subId, inv.toJson()]);
        } else if (claim == null) {
          session.send(ws, [
            'NOTICE',
            'rate-limited: demasiadas invitaciones pendientes '
                '(máximo ${session.pendingClaimsCap})',
          ]);
        }
      } else if (session.identity != null) {
        session.send(ws, [
          'NOTICE',
          'rate-limited: demasiadas invitaciones pendientes '
              '(máximo ${session.pendingClaimsCap})',
        ]);
      }
    }
    if (needsAuth) session.issueChallenge(ws);
    session.send(ws, hints.isEmpty ? ['EOSE', subId] : ['EOSE', subId, hints]);
  } finally {
    if (singleQuery) {
      final left = (session.reqBytesInFlight[ws] ?? reserved) - reserved;
      if (left <= 0) {
        session.reqBytesInFlight.remove(ws);
      } else {
        session.reqBytesInFlight[ws] = left;
      }
    }
  }
}
