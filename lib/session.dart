/// Shared relay state: connected clients and their
/// subscriptions, plus the per-connection limits and queues.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'sqlite_store.dart';
import 'write_batch.dart';
import 'group_cache.dart';
import 'output_queue.dart';
import 'ws_connection.dart';
import 'event.dart';
import 'management.dart';
import 'hex.dart';
import 'identity.dart';
import 'filter.dart';
import 'limits.dart';
import 'verification_pool.dart';
import 'reader_pool.dart';
import 'cache_lru.dart';
import 'relay_config.dart';
import 'pakrr.dart';
import 'session_stats.dart';

/// A live subscription: connection, subId and its filters.
/// This is the reference kept by the id/kind/author/tag
/// indexes of [Session].
typedef Subscription = ({WsConnection ws, String subId, List<Filter> filters});

/// The shared state of one relay instance.
///
/// Holds every live connection and subscription, the
/// subscription indexes used for live broadcast, the
/// ordered EVENT processing chain, AUTH challenges, rate
/// limits and the bounded outbound queues. Handlers read
/// and update it; it does not parse wire messages itself.
class Session {
  /// Creates the session state over [store].
  ///
  /// Optional values default to the effective [RelayConfig]
  /// (relay.toml plus environment); explicit arguments win,
  /// which is how tests shrink limits without flooding.
  Session(
    this.store, {
    this.identity,
    Set<String>? admins,
    String? publicUrl,
    int? minPowDifficulty,
    int? connectionsPerIpCap,
    int? connectionsCap,
    int? verificationWorkers,
    int verificationQueueCap = maxVerificationQueue,
    int? readerWorkers,
    int readerQueueCap = maxReaderQueue,
    RelayConfig? config,
    int? outputQueueCap,
    this.httpBurst = httpBurstPerIp,
    this.httpPerSecond = httpPerIpPerSecond,
    this.upgradeBurst = upgradeBurstPerIp,
    this.upgradesPerSecond = upgradesPerIpPerSecond,
    int? totalUpgradeBurst,
    int? totalUpgradesPerSecond,
    this.pendingClaimsCap = maxPendingClaims,
    this.negRecordsCap = maxNegRecordsPerConnection,
    this.eventChainCap = maxEventChain,
    bool seedModeration = true,
  }) : config = config ?? RelayConfig.current,
       admins = admins ?? (config ?? RelayConfig.current).admins,
       publicUrl = publicUrl ?? (config ?? RelayConfig.current).publicUrl,
       minPowDifficulty =
           minPowDifficulty ?? (config ?? RelayConfig.current).minPow,
       connectionsPerIpCap =
           connectionsPerIpCap ??
           (config ?? RelayConfig.current).maxConnectionsPerIp,
       connectionsCap =
           connectionsCap ?? (config ?? RelayConfig.current).maxConnections,
       outputQueueCap =
           outputQueueCap ?? (config ?? RelayConfig.current).outputQueueBytes,
       totalUpgradeBurst =
           totalUpgradeBurst ??
           (config ?? RelayConfig.current).totalUpgradeBurst,
       totalUpgradesPerSecond =
           totalUpgradesPerSecond ??
           (config ?? RelayConfig.current).totalUpgradesPerSecond,
       globalGroupCache = groupCacheFor(store, config ?? RelayConfig.current),
       management = Management(
         store.db,
         store.prepared,
         config ?? RelayConfig.current,
       ),
       verificationPool = VerificationPool(
         workers: verificationWorkers,
         queueCap: verificationQueueCap,
       ),
       readerPool = ReaderPool(
         store,
         workers: readerWorkers,
         queueCap: readerQueueCap,
       ) {
    // [moderation] in relay.toml: seed the NIP-86 lists at
    // startup. Insert-if-absent, so restarts never duplicate
    // and a reason set through the RPC survives. Removing a
    // line from relay.toml does NOT unban by itself (the
    // entry persists in SQLite): unban through the CLI or
    // the NIP-86 RPC, and drop the line so it is not
    // re-added on the next start.
    if (seedModeration) {
      for (final pubkey in this.config.bannedPubkeys) {
        management.addToListIfAbsent('banpubkey', pubkey, 'relay.toml');
      }
      for (final id in this.config.bannedEvents) {
        management.addToListIfAbsent('banevent', id, 'relay.toml');
      }
      for (final kind in this.config.disallowedKinds) {
        management.addToListIfAbsent('disallowkind', '$kind', 'relay.toml');
      }
    }
  }

  /// The SQLite event store behind this relay.
  final SqliteStore store;

  /// Group-commit queue for validated events
  /// (write_batch.dart): the writer isolate collects one
  /// frame of events and commits them in one transaction;
  /// OK and broadcast run from its callbacks, after the
  /// commit. Worker sessions never add to it (EVENTs
  /// forward to the writer), so their read-only store is
  /// never written through it.
  late final writeBatch = WriteBatch(
    store,
    frameMs: config.writeFrameMs,
    maxBatch: config.writeBatchMax,
  );

  PakrrStore? _pakrr;

  /// The NIP-0A PAKRR packet store, created on first use
  /// and only reachable while `nip-0a` is enabled in the
  /// configuration (see pakrr.dart).
  PakrrStore get pakrr => _pakrr ??= PakrrStore(store.db, store.prepared);

  /// The NIP-86/43/62 management state kept in SQLite.
  final Management management;

  /// In-memory statistics of this session (IPs, kinds and
  /// authors seen, periodic records): console only, never
  /// written to disk. See session_stats.dart.
  final SessionStats stats = SessionStats();

  /// The effective configuration (relay.toml plus
  /// environment): NIP-11 identity, per-cache MB budgets
  /// and limits (see relay_config.dart).
  final RelayConfig config;

  /// Isolate pool verifying Schnorr signatures in parallel;
  /// the main thread serves WebSocket, SQLite and broadcast.
  final VerificationPool verificationPool;

  /// Isolate pool running cold REQ read queries in
  /// parallel on read-only connections (reader_pool.dart);
  /// the writer, the hot cache and small replies stay on
  /// the main isolate.
  final ReaderPool readerPool;

  /// Connections that asked a cold large REQ recently,
  /// by identity, with the ask time on [_askClock]: the
  /// dispatch signal for [reqQueryBytes]. Pruned to the
  /// window on every cold large query, so it holds at
  /// most the connections asking right now.
  final _recentAskers = <Object, int>{};
  final _askClock = Stopwatch()..start();

  /// How long a cold large REQ counts as "asking now"
  /// for the reader dispatch decision.
  static const _askerWindowMicros = 25000;

  /// Whether a cold large REQ from [asker] is worth the
  /// isolate round trip: yes when another distinct
  /// connection asked one within the window (several
  /// asking at once is where the readers win) or a
  /// reader query is already in flight (a pipelining
  /// connection overlaps its own). A lone active asker
  /// stays on the main isolate, which measured faster
  /// than the round trip (latest_100 ~360 against ~404
  /// us, latest_500 ~1,739 against ~2,089, tag ~464
  /// against ~552, .tmp/bench_readers.dart); arrival
  /// spacing alone cannot tell that case from many
  /// connections serialized on the main isolate, since
  /// a main-isolate query blocks the event loop either
  /// way, so the signal is distinct askers. A null
  /// [asker] (no connection identity) always dispatches,
  /// as before this gate.
  bool _worthDispatch(Object? asker) {
    if (asker == null) return true;
    final now = _askClock.elapsedMicroseconds;
    _recentAskers[asker] = now;
    _recentAskers.removeWhere((_, at) => now - at > _askerWindowMicros);
    return readerPool.inFlight > 0 || _recentAskers.length >= 2;
  }

  /// Multi-isolate hooks (ws_workers.dart), null in the
  /// classic single-isolate relay. [onBroadcast] runs on
  /// the main isolate after an accepted event was
  /// delivered locally, so WS worker isolates can deliver
  /// it to their own subscriptions. [onAuthenticated]
  /// runs where AUTH succeeded, so the main isolate can
  /// mirror the authenticated set of a worker connection
  /// for the EVENT gates. [onManagementChange] runs after
  /// a management list write, so worker copies (banned
  /// pubkey cuckoo included) refresh instead of going
  /// stale.
  void Function(Event event)? onBroadcast;
  void Function(WsConnection ws, String pubkey)? onAuthenticated;
  void Function()? onManagementChange;

  /// True when connection admission is decided by the
  /// shard owner of each IP (ws_workers.dart): the local
  /// reserve/release counters stay unused so a connection
  /// is never counted twice, once here and once in its
  /// shard. [onIpAbuse] then routes the cooldown mark to
  /// that same shard owner.
  bool externalReservations = false;
  void Function(String ip)? onIpAbuse;

  /// Source of NIP-43 invite claim codes. Null (classic):
  /// the REQ handler mints and stores one here. A WS
  /// worker isolate cannot write, so the main isolate
  /// mints claims on demand and the worker asks for one
  /// local pool through this hook (ws_workers.dart);
  /// null from the hook means the pool is empty right now
  /// and the invite is rate-limited like a full cap.
  Future<String?> Function()? nextClaim;

  /// Multi-isolate hook: a fresh AUTH challenge was
  /// minted here; the peer isolate holding the other
  /// half of this connection (worker <-> main proxy)
  /// must record the same challenge, or the client's
  /// AUTH lands where no challenge exists.
  void Function(WsConnection ws, String challenge)? onChallengeIssued;

  /// One single-query REQ reply (ids and JSON bytes with
  /// the `more` hint, as `SqliteStore.queryBytesWithMore`):
  /// the hot cache is checked here first and a hit never
  /// leaves the main isolate; a cold reply with a total
  /// limit of at least [readerDispatchMinLimit] goes to a
  /// reader isolate when the pool can take it and
  /// [_worthDispatch] says the round trip pays, so
  /// several connections asking at once run their SQLite
  /// and JSON assembly in parallel instead of serializing
  /// behind each other and behind WebSocket/EVENT
  /// handling, while a lone asker keeps the faster
  /// main-isolate path. Small replies and every pool
  /// fallback (no file, encrypted database, full queue,
  /// dead reader) run on the main isolate exactly as
  /// before. Either way the reply is offered to the hot
  /// cache under the lookup's generation, which a write
  /// landed meanwhile makes unmatchable (the reader path
  /// rechecks instead, sqlite_queries.dart).
  Future<({List<({String id, Uint8List bytes})> events, bool? hasMore})>
  reqQueryBytes(
    List<Filter> filters, {
    required int totalLimit,
    Object? asker,
    Set<String> authenticated = const {},
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
  }) async {
    final lookup = store.queryBytesCacheLookup(
      filters,
      authenticated: authenticated,
      hideGroups: hideGroups,
      hideGroupMetadata: hideGroupMetadata,
    );
    final hit = lookup.hit;
    if (hit != null) return hit;
    var awaited = false;
    if (totalLimit >= readerDispatchMinLimit && _worthDispatch(asker)) {
      awaited = true;
      final reply = await readerPool.queryBytes(
        filters,
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata,
        trackExpiration: lookup.admit,
      );
      if (reply != null) {
        store.queryBytesCacheStore(
          lookup.key,
          lookup.generation,
          reply.events,
          reply.hasMore,
          reply.minExpiration,
          recheckGeneration: true,
          admit: lookup.admit,
        );
        return (events: reply.events, hasMore: reply.hasMore);
      }
    }
    // Main isolate, as before the pool: the same cold
    // query (with its expired purge) the synchronous
    // path always ran, offered to the cache under the
    // generation captured at lookup. Without an await
    // since the lookup, its total_changes is still exact
    // and the purge reuses it instead of re-reading.
    final cold = store.queryBytesCold(
      filters,
      authenticated: authenticated,
      hideGroups: hideGroups,
      hideGroupMetadata: hideGroupMetadata,
      knownGeneration: awaited ? null : lookup.generation,
      trackExpiration: lookup.admit,
    );
    store.queryBytesCacheStore(
      lookup.key,
      lookup.generation,
      cold.events,
      cold.hasMore,
      cold.minExpiration,
      admit: lookup.admit,
    );
    return (events: cold.events, hasMore: cold.hasMore);
  }

  /// One late batch of a REQ reply's trimmed tail,
  /// fetched by id (handlers/req_handler.dart): a batch
  /// of at least [readerDispatchMinLimit] ids goes to a
  /// reader isolate when the pool can take it and
  /// [_worthDispatch] says the round trip pays, so
  /// several slow clients draining at once run their
  /// IN-list probes and JSON assembly in parallel
  /// instead of serializing on this isolate. A small
  /// batch, a lone asker and every pool fallback fetch
  /// here exactly as before. An id deleted or expired
  /// meanwhile simply does not come back, either way.
  Future<Map<String, Uint8List>> reqBytesByIds(
    List<String> ids, {
    Object? asker,
  }) async {
    if (ids.length >= readerDispatchMinLimit && _worthDispatch(asker)) {
      final reply = await readerPool.bytesByIds(ids);
      if (reply != null) return reply;
    }
    return store.bytesByIds(ids);
  }

  /// Which of [ids] still exist and have not expired:
  /// the revalidation of a prefetched reply's unsent
  /// tail after a drain wait, dispatched to a reader
  /// under the same floor and contention signal as
  /// [reqBytesByIds], with the same main-isolate
  /// fallback.
  Future<Set<String>> reqLiveIds(List<String> ids, {Object? asker}) async {
    if (ids.length >= readerDispatchMinLimit && _worthDispatch(asker)) {
      final reply = await readerPool.liveIds(ids);
      if (reply != null) return reply;
    }
    return store.liveIds(ids);
  }

  /// One exact count (the COUNT verb and the REQ `more`
  /// hint's fallback): the main isolate's count cache
  /// answers first and a hit never dispatches; a miss
  /// goes to a reader when [_worthDispatch] says the
  /// round trip pays, so concurrent cold counts scan in
  /// parallel instead of serializing here, and every
  /// pool fallback counts here exactly as before. The
  /// reader's answer is not stored in the count cache:
  /// its generation could already be behind a write
  /// that landed while it ran, and the next count
  /// re-checks the cache here either way.
  Future<int> reqCount(
    List<Filter> filters, {
    Object? asker,
    Set<String> authenticated = const {},
    Set<String> hideGroups = const {},
    Set<String> hideGroupMetadata = const {},
  }) async {
    final cached = store.cachedCount(
      filters,
      authenticated: authenticated,
      hideGroups: hideGroups,
      hideGroupMetadata: hideGroupMetadata,
    );
    if (cached != null) return cached;
    if (_worthDispatch(asker)) {
      final reply = await readerPool.count(
        filters,
        authenticated: authenticated,
        hideGroups: hideGroups,
        hideGroupMetadata: hideGroupMetadata,
      );
      if (reply != null) return reply;
    }
    return store.count(
      filters,
      authenticated: authenticated,
      hideGroups: hideGroups,
      hideGroupMetadata: hideGroupMetadata,
    );
  }

  /// Chain of verified EVENT jobs in arrival order:
  /// signatures verify in parallel, but storing,
  /// broadcasting and answering OK happen in the order
  /// each event entered, as when everything was
  /// synchronous. A kind 5 never overtakes the event it
  /// deletes, an old replaceable never overwrites the new
  /// one by finishing verification first, and a duplicate
  /// is detected against the first. The chain is bounded:
  /// the normal path enters through the pool (bounded
  /// queue) and the exact duplicate, which skips it, is
  /// bounded by [eventChainCap] (see limits.dart).
  Future<void> _eventChain = Future<void>.value();
  var _eventsInChain = 0;

  /// Cap on jobs in the EVENT chain; configurable so tests
  /// need not flood 1,024 events.
  final int eventChainCap;

  /// Jobs in the EVENT chain right now (waiting plus running).
  int get eventsInChain => _eventsInChain;

  /// True if the job entered the chain; false if it is full
  /// and the caller must reject with `rate-limited` without
  /// storing. An exact duplicate may only take half the
  /// chain, so a duplicate flood cannot starve new events.
  bool enqueueEvent(Future<void> Function() task, {bool isDuplicate = false}) {
    final cap = isDuplicate ? eventChainCap ~/ 2 : eventChainCap;
    if (_eventsInChain >= cap) return false;
    _eventsInChain++;
    _eventChain = _eventChain
        .then((_) => task())
        .catchError(
          (Object e, StackTrace s) =>
              stderr.writeln('error procesando EVENT: $e\n$s'),
        )
        .whenComplete(() => _eventsInChain--);
    return true;
  }

  /// Relay identity (signs NIP-43) and extra NIP-86 admins.
  final RelayIdentity? identity;
  final Set<String> admins;

  /// Public relay URL (ws://...), for NIP-62/86/98. When
  /// null it is derived from each request's Host header.
  final String? publicUrl;

  /// NIP-13: minimum proof-of-work difficulty required of
  /// every EVENT. 0 (the default) requires none.
  final int minPowDifficulty;

  /// Live NIP-77 negentropy sessions per connection:
  /// subId to state.
  final negentropySessions = <WsConnection, Map<String, Object>>{};

  /// Live NIP-43 invite (kind 28935) per connection: a
  /// repeated REQ reuses it instead of minting a new claim.
  final invites = <WsConnection, Event>{};

  /// Cap on pending claims for automatic minting;
  /// configurable so tests need not mint 1,000.
  final int pendingClaimsCap;

  /// Cap on Negentropy records kept per connection across
  /// all its sessions; configurable for tests.
  final int negRecordsCap;

  /// Global NIP-29 group cache, shared by every session of
  /// this store under its own MB budget, not per connection.
  final GroupCache globalGroupCache;

  /// View of the global state cache (kept for tests and
  /// benches that measure its size).
  CacheLruBytes<String, Object?> get groupCache => globalGroupCache.states;

  /// Live subscriptions per connection: subId to filters.
  final clients = <WsConnection, Map<String, List<Filter>>>{};

  /// Event ids already delivered to each subscription,
  /// history and live alike, so one event never reaches
  /// the same subscription twice. The two paths race in
  /// multi-isolate mode: an event stored just before a
  /// REQ is in its history reply, and the main isolate's
  /// broadcast announcement can still reach the worker
  /// after EOSE, while the subscription is registered
  /// (the client's CLOSE is in flight), delivering it
  /// again live under the old subId; a client collecting
  /// its next query then sees one extra event from the
  /// previous one (Python bench NIP-51/69/87 flakes,
  /// 2026-12-20). The reverse race exists too: live
  /// delivery while the history query awaits, then the
  /// history includes it. Both paths mark here before
  /// sending and skip an id already marked; marking is
  /// synchronous in the isolate that owns the
  /// subscription, so check-and-mark cannot interleave.
  /// Keyed by the subscription record itself (its
  /// filters list is the registration identity, so a
  /// reopened subId starts clean) and bounded FIFO
  /// across subscriptions: the announcement lag this
  /// covers is short, and the cap keeps a long-lived
  /// feed from retaining every id it ever received.
  final _delivered = <Subscription, Set<String>>{};
  final _deliveredOrder = ListQueue<(Subscription, String)>();
  static const _deliveredCap = 65536;

  /// Marks [eventId] as delivered to [sub]; returns
  /// true when it already was, meaning the caller must
  /// not send it again (see [_delivered]).
  bool markDelivered(Subscription sub, String eventId) {
    final ids = _delivered.putIfAbsent(sub, () => {});
    if (!ids.add(eventId)) return true;
    _deliveredOrder.add((sub, eventId));
    while (_deliveredOrder.length > _deliveredCap) {
      final (oldSub, oldId) = _deliveredOrder.removeFirst();
      final oldIds = _delivered[oldSub];
      if (oldIds != null && oldIds.remove(oldId) && oldIds.isEmpty) {
        _delivered.remove(oldSub);
      }
    }
    return false;
  }

  /// Subscription index by kind for live broadcast:
  /// testing every event against every live subscription
  /// cost O(connections x 20 subs x 10 filters) on the
  /// main thread — measured with
  /// an external bench, 90 connections with
  /// 18,000 filters of foreign kinds raised a kind 1 OK
  /// from 3.83 to 4.92 ms median, and at the 1,000
  /// connection cap it would be 200,000 filters per event.
  /// A filter with `kinds` can only match if the event
  /// kind is in its list (Filter.matches), so each
  /// subscription is indexed under every kind it asks
  /// for; those with some filter without `kinds` go to
  /// [_subsWithoutKinds] and are always candidates. A
  /// filter with `kinds: []` never matches and indexes
  /// nothing. Semantics do not change: broadcast tests
  /// only the candidates with matches, and a subscription
  /// in both sets is tested once.
  final _subsByKind = <int, Set<Subscription>>{};
  final _subsWithoutKinds = <Subscription>{};

  /// Cap on the kind union for kind indexing, like the
  /// id/author/tag caps below: a valid REQ brings up to
  /// 10 filters x 1,000 distinct kinds, and uncapped the
  /// subscription stayed referenced under all 10,000
  /// kinds (200,000 references per connection with its 20
  /// subs), retained while it lived and walked whole on
  /// put/remove — measured with
  /// an external bench, 30 connections
  /// x 20 such subs took 20.7 s to build and raised RSS
  /// from 348 to 676 MB; with the cap, 11.4 s and 351 to
  /// 504 MB (what remains is the kind list the client
  /// sent and the filter retains). Over the cap the
  /// subscription goes to [_subsWithoutKinds] (always a
  /// candidate, tested with matches, whose kind set is
  /// O(1)): it creates no new worst case per event,
  /// because omitting `kinds` already leaves the sub in
  /// that set with a minimal REQ. An honest feed kind
  /// list stays far below 64.
  static const _maxIndexedKinds = 64;

  /// Subscriptions in both sets (some filter without
  /// `kinds` and another with kinds): the only ones that
  /// can come out twice from [candidates]. With none,
  /// building the candidates needs no deduplication —
  /// before, a fresh seen set was built per broadcast
  /// event, hashing every candidate even with no possible
  /// overlap, costing ~1.9 ms/event with 1,800 kinds[1]
  /// candidates of a foreign author
  /// (external benches; over WS with Python users).
  final _mixedSubs = <Subscription>{};

  /// Index by id for live broadcast: a subscription
  /// where EVERY filter asks for exact `ids` (hex64, as
  /// REQ requires) can only match if the event id is in
  /// the union of those ids, so it is indexed under each
  /// one and enters no other index. Without this, 90
  /// connections x 20 ids-only[foreign] subs (the client
  /// waiting on one specific event) fell into
  /// [_subsWithoutKinds] and were 1,800 candidates tested
  /// with matches on every honest event (~90 µs/event on
  /// the main thread, external benches; WS controls
  /// with Python users; at the 1,000 connection
  /// cap it would be 20,000, ~1 ms/event). The per-sub id
  /// cap bounds the references the index multiplies: a
  /// large list still goes by kind/without kinds, as
  /// before. A filter without `ids`, or with a non-exact
  /// hex64 id (prefix), disqualifies the whole
  /// subscription: that filter could match any id. Tested
  /// before author and tag: it is the most selective
  /// index.
  final _subsById = <String, Set<Subscription>>{};
  static const _maxIndexedIds = 16;

  /// Index by author for live broadcast: a subscription
  /// where EVERY filter asks for exact `authors` (hex64,
  /// as REQ requires) can only match if the event author
  /// is in the union of those authors, so it is indexed
  /// under each one and enters neither the kind index nor
  /// [_subsWithoutKinds]. Without this, 90 connections x
  /// 20 kinds[1] subs of a foreign author were 1,800
  /// candidates tested with matches on every honest kind
  /// 1 (~89 µs/event on the main thread, external
  /// benches; WS controls with Python users; at the
  /// 1,000 connection cap it would be 20,000, ~1
  /// ms/event). The per-sub author cap bounds the
  /// references the index multiplies: a large follow list
  /// still goes by the kind index, as before. A filter
  /// without `authors`, or with a non-exact hex64 author
  /// (prefix), disqualifies the whole subscription: that
  /// filter could match any author.
  final _subsByAuthor = <String, Set<Subscription>>{};
  static const _maxIndexedAuthors = 16;

  /// Index by tag for live broadcast: a subscription
  /// where EVERY filter shares a tag letter (`#t`
  /// hashtag, `#h` group, `#p` mentions) can only match
  /// if the event carries that letter with a value from
  /// the filters' union, so it is indexed under each
  /// (letter, value) of the common letter with the
  /// smallest union and enters neither the kind index nor
  /// [_subsWithoutKinds]. Without this, 90 connections x
  /// 20 subs kinds[1] #t[foreign] were 1,800 candidates
  /// tested with matches on every honest kind 1 (~336
  /// µs/event on the main thread, external benches;
  /// WS controls with Python users; at the
  /// 1,000 connection cap it would be 20,000, ~3.7
  /// ms/event). The per-sub value cap bounds the
  /// references the index multiplies: a large list still
  /// goes by the kind index, as before. Tested after the
  /// author index, which is more selective; a filter
  /// without the common letter disqualifies the whole
  /// subscription.
  final _subsByTag = <(String, String), Set<Subscription>>{};
  static const _maxIndexedTagValues = 16;

  /// (common letter, value union) of a tag-indexable
  /// subscription (see [_subsByTag]), or null if it goes
  /// by kind/without kinds. The empty union (every filter
  /// with that letter in `[]`) never matches and is
  /// indexed nowhere.
  (String, Set<String>)? _tagOf(List<Filter> filters) {
    if (filters.isEmpty) return null;
    var common = filters.first.tagFilters.keys.toSet();
    for (final f in filters.skip(1)) {
      common.retainWhere(f.tagFilters.containsKey);
      if (common.isEmpty) return null;
    }
    (String, Set<String>)? best;
    for (final letter in common) {
      final values = <String>{};
      var overCap = false;
      for (final f in filters) {
        for (final value in f.tagFilters[letter]!) {
          values.add(value);
          if (values.length > _maxIndexedTagValues) {
            overCap = true;
            break;
          }
        }
        if (overCap) break;
      }
      if (overCap) continue;
      if (best == null || values.length < best.$2.length) {
        best = (letter, values);
        if (values.isEmpty) break;
      }
    }
    return best;
  }

  /// Exact ids of an id-indexable subscription (see
  /// [_subsById]), or null if it goes by another index.
  /// The empty union (every filter with `ids: []`) never
  /// matches and is indexed nowhere.
  Set<String>? _idsOf(List<Filter> filters) {
    if (filters.isEmpty) return null;
    final ids = <String>{};
    for (final f in filters) {
      final fromFilter = f.ids;
      if (fromFilter == null) return null;
      for (final id in fromFilter) {
        if (id.length != 64) return null;
        ids.add(id);
        if (ids.length > _maxIndexedIds) return null;
      }
    }
    return ids;
  }

  /// Exact authors of an author-indexable subscription
  /// (see [_subsByAuthor]), or null if it goes by
  /// kind/without kinds. The empty union (every filter
  /// with `authors: []`) never matches and is indexed
  /// nowhere.
  Set<String>? _authorsOf(List<Filter> filters) {
    if (filters.isEmpty) return null;
    final authors = <String>{};
    for (final f in filters) {
      final fromFilter = f.authors;
      if (fromFilter == null) return null;
      for (final author in fromFilter) {
        if (author.length != 64) return null;
        authors.add(author);
        if (authors.length > _maxIndexedAuthors) return null;
      }
    }
    return authors;
  }

  /// (requested kinds, goes to without-kinds?) of a
  /// subscription, to index and deindex it the same way.
  /// It goes to without-kinds if some filter has no
  /// `kinds` or if the union passes [_maxIndexedKinds]
  /// (then kinds comes back empty: indexed under no kind
  /// and not mixed). The cut is early: putting/removing a
  /// 10,000-kind sub does not build the whole union to
  /// decide.
  (Set<int>, bool) _kindsOf(List<Filter> filters) {
    final kinds = <int>{};
    var withoutKinds = false;
    for (final f in filters) {
      if (f.kinds == null) {
        withoutKinds = true;
      } else {
        for (final kind in f.kinds!) {
          kinds.add(kind);
          if (kinds.length > _maxIndexedKinds) return (const {}, true);
        }
      }
    }
    return (kinds, withoutKinds);
  }

  /// Registers or replaces subscription [subId] of [ws] in
  /// the client map and the id/kind/author/tag indexes, in
  /// the same step.
  void putSubscription(WsConnection ws, String subId, List<Filter> filters) {
    final subs = clients[ws];
    if (subs == null) return;
    removeSubscription(ws, subId);
    subs[subId] = filters;
    final ref = (ws: ws, subId: subId, filters: filters);
    final ids = _idsOf(filters);
    if (ids != null) {
      for (final id in ids) {
        _subsById.putIfAbsent(id, () => {}).add(ref);
      }
      return;
    }
    final authors = _authorsOf(filters);
    if (authors != null) {
      for (final author in authors) {
        _subsByAuthor.putIfAbsent(author, () => {}).add(ref);
      }
      return;
    }
    final tag = _tagOf(filters);
    if (tag != null) {
      for (final value in tag.$2) {
        _subsByTag.putIfAbsent((tag.$1, value), () => {}).add(ref);
      }
      return;
    }
    final (kinds, withoutKinds) = _kindsOf(filters);
    if (withoutKinds) {
      _subsWithoutKinds.add(ref);
      if (kinds.isNotEmpty) _mixedSubs.add(ref);
    }
    for (final kind in kinds) {
      _subsByKind.putIfAbsent(kind, () => {}).add(ref);
    }
  }

  /// Drops subscription [subId] of [ws] (CLOSE, rejected or
  /// replaced REQ, disconnect) from the map and the indexes
  /// at once, so no reference outlives the close.
  void removeSubscription(WsConnection ws, String subId) {
    final filters = clients[ws]?.remove(subId);
    if (filters == null) return;
    final ref = (ws: ws, subId: subId, filters: filters);
    // Its delivered ids go with it: a reopened subId is
    // a new subscription (new filters list, new record)
    // and must receive its history whole. Stale FIFO
    // entries for this record evict nothing later.
    _delivered.remove(ref);
    final ids = _idsOf(filters);
    if (ids != null) {
      for (final id in ids) {
        final bucket = _subsById[id];
        if (bucket != null && bucket.remove(ref) && bucket.isEmpty) {
          _subsById.remove(id);
        }
      }
      return;
    }
    final authors = _authorsOf(filters);
    if (authors != null) {
      for (final author in authors) {
        final bucket = _subsByAuthor[author];
        if (bucket != null && bucket.remove(ref) && bucket.isEmpty) {
          _subsByAuthor.remove(author);
        }
      }
      return;
    }
    final tag = _tagOf(filters);
    if (tag != null) {
      for (final value in tag.$2) {
        final key = (tag.$1, value);
        final bucket = _subsByTag[key];
        if (bucket != null && bucket.remove(ref) && bucket.isEmpty) {
          _subsByTag.remove(key);
        }
      }
      return;
    }
    _subsWithoutKinds.remove(ref);
    _mixedSubs.remove(ref);
    for (final kind in _kindsOf(filters).$1) {
      final bucket = _subsByKind[kind];
      if (bucket != null && bucket.remove(ref) && bucket.isEmpty) {
        _subsByKind.remove(kind);
      }
    }
  }

  /// Subscriptions that could match [event]: the kindless
  /// ones plus those indexed under its kind, id, author or
  /// a tag (letter, value) pair, without repeats. Callers
  /// still confirm each candidate with the filter itself.
  /// The only possible overlaps are without-kinds ∩ kind
  /// (mixed) and a tag sub under two values the event
  /// carries at once: without them each set is iterated
  /// as is (or concatenated unhashed) and only with them
  /// is the contains/seen set paid per candidate. The
  /// returned iterable may be the live set, as before:
  /// whoever broadcasts does not drop subscriptions in
  /// the same step (queue saturation defers the drop to a
  /// microtask, see [register]).
  Iterable<Subscription> candidates(Event event) {
    final byKind = _subsByKind[event.kind];
    final byId = _subsById[event.id];
    final byAuthor = _subsByAuthor[event.pubkey];
    final hasKind = byKind != null && byKind.isNotEmpty;
    final hasId = byId != null && byId.isNotEmpty;
    final hasAuthor = byAuthor != null && byAuthor.isNotEmpty;
    // Tag buckets the event touches, without repeating
    // the same bucket if the event repeats the value.
    final byTag = <Set<Subscription>>[];
    if (_subsByTag.isNotEmpty) {
      for (final t in event.tags) {
        if (t.length < 2 || t[0].length != 1) continue;
        final bucket = _subsByTag[(t[0], t[1])];
        if (bucket != null &&
            bucket.isNotEmpty &&
            !byTag.any((c) => identical(c, bucket))) {
          byTag.add(bucket);
        }
      }
    }
    final sources =
        (_subsWithoutKinds.isEmpty ? 0 : 1) +
        (hasKind ? 1 : 0) +
        (hasId ? 1 : 0) +
        (hasAuthor ? 1 : 0) +
        byTag.length;
    if (sources == 0) return const [];
    if (sources == 1) {
      if (_subsWithoutKinds.isNotEmpty) return _subsWithoutKinds;
      if (hasKind) return byKind;
      if (hasId) return byId;
      if (hasAuthor) return byAuthor;
      return byTag.single;
    }
    return () sync* {
      yield* _subsWithoutKinds;
      if (hasKind) {
        if (_mixedSubs.isEmpty) {
          yield* byKind;
        } else {
          for (final sub in byKind) {
            if (!_subsWithoutKinds.contains(sub)) yield sub;
          }
        }
      }
      if (hasId) yield* byId;
      if (hasAuthor) yield* byAuthor;
      if (byTag.length == 1) {
        yield* byTag.single;
      } else if (byTag.length > 1) {
        final seen = <Subscription>{};
        for (final bucket in byTag) {
          for (final sub in bucket) {
            if (seen.add(sub)) yield sub;
          }
        }
      }
    }();
  }

  /// WebSocket connection caps (see limits.dart);
  /// configurable so tests need not open 100 connections.
  final int connectionsPerIpCap;
  final int connectionsCap;

  /// Per-connection outbound queue cap (see limits.dart);
  /// configurable to test the cutoff without 16 MiB.
  final int outputQueueCap;

  /// Bounded outbound queue of each live connection
  /// (backpressure).
  final outputQueues = <WsConnection, OutputQueue>{};

  /// Retained bytes reserved by single-query REQ replies
  /// in flight per connection (req_handler.dart): each
  /// reply trims its prefetched bytes to the queue budget
  /// left by the reservations already here, so concurrent
  /// REQs on one connection cannot pin more than
  /// [outputQueueCap] in fetched-but-unsent events (the
  /// trimmed tail is fetched in batches by id instead).
  /// Entries are removed when the reservation returns to
  /// zero.
  final reqBytesInFlight = <WsConnection, int>{};

  /// Registers a freshly upgraded connection: empty
  /// subscriptions, its IP for the quota and a bounded
  /// outbound pump. A saturated queue (a client that does
  /// not read) drops that connection and cools its IP down.
  void register(WsConnection ws, String ip) {
    stats.noteConnect(ip);
    clients[ws] = {};
    ips[ws] = ip;
    late final OutputQueue queue;
    queue = OutputQueue(
      outputQueueCap,
      onSaturate: () {
        // Slow consumer = abuse disconnect: the IP cools
        // down before it can reconnect (reconnect wait
        // config).
        markIpAbuse(ip);
        Future.microtask(() async {
          forget(ws);
          await queue.pumpDone.timeout(
            const Duration(seconds: 5),
            onTimeout: () {},
          );
          try {
            await ws.close(1008, 'consumidor lento: cola de salida llena');
          } catch (_) {}
        });
      },
    );
    outputQueues[ws] = queue;
    queue.pump(ws);
  }

  /// Orderly close when stopping the relay: waits for the
  /// pump to deliver what is queued before the close frame;
  /// if it does not drain in 2 seconds it closes anyway.
  Future<void> closeConnection(WsConnection ws) async {
    final queue = outputQueues[ws];
    forget(ws);
    if (queue != null) {
      await queue.pumpDone.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
    }
    try {
      await ws.close();
    } catch (_) {}
  }

  /// IP of each live connection; the quota reservation is
  /// made before the upgrade and released on close or on a
  /// failed upgrade.
  final ips = <WsConnection, String>{};
  final _connectionsByIp = <String, int>{};

  /// Distinct IPs among live connections right now, for
  /// the periodic console statistics line. Counts only;
  /// the addresses themselves are never printed.
  int get distinctConnectedIps => ips.values.toSet().length;
  var _connections = 0;

  /// Reserves one connection slot for [ip]; false when the
  /// global or per-IP cap is already reached.
  bool reserveConnection(String ip) {
    if (externalReservations) return true;
    if (_connections >= connectionsCap ||
        (_connectionsByIp[ip] ?? 0) >= connectionsPerIpCap) {
      return false;
    }
    _connections++;
    _connectionsByIp[ip] = (_connectionsByIp[ip] ?? 0) + 1;
    return true;
  }

  /// Releases a slot previously reserved for [ip].
  void releaseReservation(String ip) {
    if (externalReservations) return;
    _connections--;
    final left = (_connectionsByIp[ip] ?? 1) - 1;
    if (left <= 0) {
      _connectionsByIp.remove(ip);
    } else {
      _connectionsByIp[ip] = left;
    }
  }

  /// NIP-42: AUTH challenge issued per connection and the
  /// pubkeys already authenticated on it. The challenge is
  /// issued on demand, not on connect.
  final challenges = <WsConnection, String>{};
  final authenticated = <WsConnection, Set<String>>{};

  /// Per-connection rate limit buckets (see limits.dart).
  final buckets = <WsConnection, TokenBucket>{};

  /// True if [ws] may send another message within its
  /// per-connection rate limit.
  bool allowMessage(WsConnection ws) => buckets
      .putIfAbsent(
        ws,
        () => TokenBucket(
          burst: config.messageBurst,
          perSecond: config.messagesPerSecond,
        ),
      )
      .allow();

  /// Per-IP reconnect cooldown after abuse
  /// (config.reconnectWaitSeconds; 0 = disabled): IP to
  /// the instant until which the WS upgrade is rejected
  /// with 429. Only marked for abuse (full outbound
  /// queue, excess connections, sustained rate limit),
  /// never for a normal disconnect: the honest client
  /// reconnects at once.
  final _ipCooldown = <String, DateTime>{};
  final _rateRejections = <WsConnection, int>{};

  /// Marks [ip] as abusive: it must wait out the configured
  /// reconnect cooldown before upgrading again. Never called
  /// for a normal disconnect.
  void markIpAbuse(String ip) {
    final route = onIpAbuse;
    if (route != null) {
      route(ip);
      return;
    }
    final wait = config.reconnectWaitSeconds;
    if (wait <= 0 || ip.isEmpty) return;
    _ipCooldown[ip] = DateTime.now().add(Duration(seconds: wait));
    // Pruning: the map does not grow with cooled old IPs.
    if (_ipCooldown.length > 4096) {
      final now = DateTime.now();
      _ipCooldown.removeWhere((_, end) => end.isBefore(now));
    }
  }

  /// Seconds [ip] still has to wait before reconnecting
  /// (0 means it may connect now).
  int reconnectWaitSeconds(String ip) {
    final end = _ipCooldown[ip];
    if (end == null) return 0;
    final remaining = end.difference(DateTime.now()).inSeconds;
    if (remaining <= 0) {
      _ipCooldown.remove(ip);
      return 0;
    }
    return remaining + 1;
  }

  /// Counts a rate-limit rejection; true once it is sustained
  /// (200 on the connection) and it must be cut and cooled.
  bool recordRateRejection(WsConnection ws) {
    final n = (_rateRejections[ws] ?? 0) + 1;
    _rateRejections[ws] = n;
    if (n < 200) return false;
    final ip = ips[ws];
    if (ip != null) markIpAbuse(ip);
    return true;
  }

  /// Cap on rate-limited notices per connection: reject
  /// silently, warn at most once per second.
  final rateNotices = <WsConnection, LimitedNotice>{};

  /// True if a rate-limited notice may be sent to [ws] now.
  bool shouldWarnRateLimit(WsConnection ws) =>
      rateNotices.putIfAbsent(ws, LimitedNotice.new).shouldWarn();

  /// HTTP rate limit per IP (see limits.dart); configurable
  /// so tests need not make 60 requests.
  final int httpBurst;
  final int httpPerSecond;

  /// Per-IP buckets (HTTP and WS upgrade) with pruning:
  /// see [_IpBuckets].
  late final _httpBuckets = _IpBuckets(httpBurst, httpPerSecond);
  late final _upgradeBuckets = _IpBuckets(upgradeBurst, upgradesPerSecond);

  /// WebSocket upgrade rate limit per IP; configurable so
  /// tests need not make 120 handshakes.
  final int upgradeBurst;
  final int upgradesPerSecond;

  /// Global WS upgrade burst in effect: the constructor
  /// argument, else [limits] total_upgrade_burst from
  /// relay.toml (default 1000). In multi-isolate mode
  /// each shard owner holds a bucket of this size for
  /// its IPs (ws_shard.dart).
  final int totalUpgradeBurst;

  /// Sustained global WS upgrades per second in effect
  /// ([limits] total_upgrades_per_second, default 100).
  final int totalUpgradesPerSecond;

  /// Global upgrade bucket: bounds churn rotating IPs,
  /// where each new IP brings its whole burst.
  late final _totalUpgradeBucket = TokenBucket(
    burst: totalUpgradeBurst,
    perSecond: totalUpgradesPerSecond,
  );

  /// IPs with a live HTTP bucket (for tests and diagnostics).
  int get httpBucketCount => _httpBuckets.count;

  /// True if an HTTP request from [ip] is within its rate limit.
  bool allowHttp(String ip) => _httpBuckets.allow(ip);

  /// True if a WebSocket upgrade from [ip] is within pace
  /// (per-IP and global buckets); false means churn, reject
  /// with 429 before reserving a slot or handshaking.
  bool allowUpgrade(String ip) =>
      _upgradeBuckets.allow(ip) && _totalUpgradeBucket.allow();

  /// Sends the connection's AUTH challenge, generating it
  /// only the first time: it is per connection and reused,
  /// so an AUTH already being signed stays valid.
  /// Re-sending the same one does not change semantics
  /// (the client that missed it receives it anyway) and
  /// the per-request cost stays at the AUTH jsonEncode.
  /// Measured with an external bench: 50 REQ on
  /// one connection used to mint 50 distinct challenges
  /// and the AUTH with the first was rejected for a
  /// mismatched challenge; generating one cost ~60-90 µs
  /// on the main thread (Random.secure + 32 bytes to
  /// hex), chargeable 20 times/s per connection asking
  /// kinds[1059] (x100 connections per IP).
  String issueChallenge(WsConnection ws) {
    var challenge = challenges[ws];
    if (challenge == null) {
      final rnd = Random.secure();
      challenge = bytesToHex(List.generate(32, (_) => rnd.nextInt(256)));
      challenges[ws] = challenge;
      onChallengeIssued?.call(ws, challenge);
    }
    send(ws, ['AUTH', challenge]);
    return challenge;
  }

  /// Forgets [ws] completely: releases its IP slot, drops its
  /// subscriptions from every index and clears its AUTH,
  /// negentropy, invite, rate-limit and queue state.
  /// Idempotent; safe to call twice.
  void forget(WsConnection ws) {
    // Idempotent: onDone and stop() may call it twice.
    final ip = ips.remove(ws);
    if (ip != null) releaseReservation(ip);
    // Drop the subscriptions from the id/kind/author/tag
    // indexes before releasing the connection: otherwise
    // broadcast would keep testing (and retaining) the
    // filters of a client that already left.
    for (final subId in clients[ws]?.keys.toList() ?? const <String>[]) {
      removeSubscription(ws, subId);
    }
    clients.remove(ws);
    challenges.remove(ws);
    authenticated.remove(ws);
    negentropySessions.remove(ws);
    invites.remove(ws);
    buckets.remove(ws);
    _rateRejections.remove(ws);
    rateNotices.remove(ws);
    outputQueues.remove(ws)?.close();
  }

  /// Sends a wire message (a JSON array) to [ws], bounding
  /// echoed control text (OK/CLOSED/NOTICE/NEG-ERR) first.
  void send(WsConnection ws, List<dynamic> message) {
    // OK order per connection: an immediate OK (rejection,
    // invalid signature) must not overtake OKs of earlier
    // events still collecting in the write batch, so the
    // batch commits first. Batch callbacks send their OKs
    // with the batch already drained, so this never
    // recurses (write_batch.dart).
    if (message.isNotEmpty && message[0] == 'OK' && writeBatch.pending > 0) {
      writeBatch.flush();
    }
    // Echo safety net (see limits.dart, boundedEcho):
    // control replies never need more than maxEchoControl
    // characters per element; a reason quoting a giant
    // tag or a malformed id does not inflate the output.
    // EVENT/EOSE/COUNT/AUTH/NEG-MSG are untouched: they
    // carry already validated events or ids. The mapped
    // copy is only built when some element actually
    // exceeds the bound (the usual reply does not):
    // boundedEcho returns shorter strings unchanged, so
    // skipping the copy changes nothing on the wire.
    if (message.isNotEmpty &&
        const {'OK', 'CLOSED', 'NOTICE', 'NEG-ERR'}.contains(message[0]) &&
        message.any((e) => e is String && e.length > maxEchoControl)) {
      message = [
        for (final e in message)
          e is String ? boundedEcho(e, maxEchoControl) : e,
      ];
    }
    // Flat replies (OK/EOSE/NOTICE/CLOSED/AUTH/NEG-*) are
    // encoded straight to UTF-8 bytes (jsonArrayBytes in
    // event.dart) instead of jsonEncode plus the queue's
    // utf8.encode re-scan; anything else (COUNT/EVENT
    // maps) keeps the old path byte for byte.
    final bytes = jsonArrayBytes(message);
    if (bytes != null) {
      sendBytes(ws, bytes);
    } else {
      sendText(ws, jsonEncode(message));
    }
  }

  /// Sends a text message through the connection's bounded
  /// outbound queue, UTF-8 encoded once; silently dropped
  /// when there is no queue (already forgotten or cut).
  void sendText(WsConnection ws, String text) {
    outputQueues[ws]?.enqueue(text);
  }

  /// Sends already UTF-8-encoded bytes: broadcast encodes
  /// once per subId and shares the bytes across subscribers.
  /// Silently dropped when there is no queue.
  void sendBytes(WsConnection ws, Uint8List bytes) {
    outputQueues[ws]?.enqueueBytes(bytes);
  }

  /// Sends an EVENT payload assembled behind frame-header
  /// headroom (broadcast.dart assembleEventFrame) through
  /// the same bounded queue; silently dropped when there
  /// is no queue.
  void sendFramed(WsConnection ws, (Uint8List, int) framed) {
    outputQueues[ws]?.enqueueFramed(framed.$1, framed.$2);
  }

  /// Waits for [ws]'s outbound queue to drain (large REQ
  /// replies go out in batches).
  Future<void> waitForDrain(WsConnection ws) =>
      outputQueues[ws]?.waitForDrain() ?? Future<void>.value();
}

/// Per-IP token buckets with last-use pruning, so rotating
/// IPs cannot grow the map without bound; pruning is
/// amortized to at most one scan per second.
class _IpBuckets {
  _IpBuckets(this.burst, this.perSecond);

  final int burst;
  final int perSecond;
  final _buckets = <String, (TokenBucket, int)>{};
  var _lastPruneMs = 0;

  int get count => _buckets.length;

  bool allow(String ip) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_buckets.length > 4096 && now - _lastPruneMs >= 1000) {
      _lastPruneMs = now;
      final inactiveMs = burst * 1000 ~/ perSecond;
      _buckets.removeWhere((_, v) => now - v.$2 >= inactiveMs);
    }
    final bucket =
        _buckets[ip]?.$1 ?? TokenBucket(burst: burst, perSecond: perSecond);
    _buckets[ip] = (bucket, now);
    return bucket.allow();
  }
}
