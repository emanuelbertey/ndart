/// Relay configuration in TOML (`relay.toml`): everything
/// tunable in one file — the NIP-11 identity, the MB budget
/// of EACH cache per type, the limits and the reconnect
/// wait. Precedence: environment, then relay.toml, then the
/// defaults in this file. No dependencies: a small parser
/// for the TOML subset used here (sections, key = number /
/// bool / string / string list, `#` comments). An invalid
/// file means a clear warning and the defaults, never a
/// crash. Full example: relay.example.toml.
library;

import 'dart:io';

import 'banlist.dart';
import 'config_path.dart';
import 'experimental.dart';

export 'banlist.dart' show normalizeModerationId;

/// The effective relay configuration. The cache defaults add
/// up to about 504 MB (not counting the output queue, which
/// is per connection): lowering everything to about 128 MB
/// or raising it to GB is just editing the numbers in the
/// cache section of relay.toml, one MB budget per cache.
class RelayConfig {
  /// Creates a configuration; every field defaults to the
  /// relay's built-in value, so `const RelayConfig()` is
  /// the stock setup.

  const RelayConfig({
    this.engine = 'nostr+c',
    this.name = 'ndart',
    this.nameExplicit = false,
    this.software = 'spacebit',
    this.version = '0.1.0',
    this.description = 'Open-source Nostr relay in Dart + SQLite',
    this.descriptionExplicit = false,
    this.iconUrl,
    this.bannerUrl,
    this.contact,
    this.publicUrl,
    this.admins = const {},
    this.minPow = 0,
    this.wsWorkers = 8,
    this.sqlReaderWorkers = 0,
    this.sqlReaderWorkersExplicit = false,
    this.verificationCacheMb = 32,
    this.groupsCacheMb = 128,
    this.countsCacheMb = 16,
    this.queriesCacheMb = 32,
    this.cuckooCacheMb = 8,
    this.preparedCacheMb = 16,
    this.outputQueueMb = 16,
    this.sqliteCacheMb = 256,
    this.maxMessage = 131072,
    this.maxSubscriptions = 20,
    this.maxFilters = 10,
    this.maxFilterValues = 1000,
    this.maxLimit = 1000,
    this.maxTags = 2000,
    this.maxAuthenticatedPerConnection = 16,
    this.maxConnectionsPerIp = 100,
    this.maxConnections = 1000,
    this.messageBurst = 60,
    this.messagesPerSecond = 20,
    this.totalUpgradeBurst = 1000,
    this.totalUpgradesPerSecond = 100,
    this.reconnectWaitSeconds = 0,
    this.autoPush = false,
    this.publicationRelays = const [],
    this.publicationIntervalSeconds = 3600,
    this.databaseEncryption = 'none',
    this.databaseKeyEnv = 'NDART_DB_KEY',
    this.databaseRaw = false,
    this.databaseVacuum = false,
    this.writeFrameMs = 25,
    this.writeBatchMax = 1000,
    this.ftsFlushSeconds = 1,
    this.ftsFlushMax = 10000,
    this.walCheckpointMb = 256,
    this.nativeSecp256k1 = true,
    this.nativeJson = true,
    this.sourcePath,
    this.experimentalNips = const {},
    this.privateEvents = true,
    this.devMode = false,
    this.bannedPubkeys = const {},
    this.bannedEvents = const {},
    this.disallowedKinds = const {},
  });

  // [engine]
  /// Relay engine (`name` under `[engine]`, or the
  /// `NDART_ENGINE` environment variable): 'nostr+c'
  /// (the default) runs the nostr+c relay written in C
  /// through FFI when its prebuilt libnostrc binary is
  /// bundled for this platform (nostrc_binaries.yaml,
  /// hook/build.dart, nostrc_engine.dart); 'dart' runs
  /// the Dart + SQLite relay in this package. The
  /// executable falls back to the Dart engine, with a
  /// printed warning, when the C library is not
  /// available for the platform or when database
  /// encryption is on (the C engine does not encrypt
  /// its store), so startup never breaks over the
  /// engine choice. The two engines keep separate
  /// data: the C engine stores under `<sqlite
  /// path>.nostrc/`, the Dart engine in the SQLite
  /// file, and neither reads the other's events.
  final String engine;

  /// True when the nostr+c C engine is selected.
  bool get engineIsNostrc => engine == 'nostr+c';

  /// Why the executable will run the Dart engine
  /// instead of nostr+c, or null when it should try
  /// the C engine first. Library availability is not
  /// known here (it is a build-time asset), so a null
  /// here can still fall back at startup when
  /// libnostrc is absent for the platform.
  String? get engineFallbackReason {
    if (!engineIsNostrc) return 'engine = "dart" in the configuration';
    if (databaseEncryption != 'none') {
      return 'database encryption = "$databaseEncryption" is on and '
          'the nostr+c engine does not encrypt its store';
    }
    return null;
  }

  // [server]
  /// Relay name declared in NIP-11 (initial value; NIP-86
  /// changerelayname overrides it at runtime).
  final String name;

  /// Whether [name] was explicitly written in relay.toml
  /// (set by [RelayConfig.load]). The nostr+c engine
  /// treats an option name as fixed and lets it win over
  /// the NIP-86 changerelayname value, so the executable
  /// only passes the name to that engine when it was
  /// explicitly configured; otherwise the C engine's own
  /// default applies and changerelayname works, like in
  /// the Dart engine. Same for [descriptionExplicit].
  final bool nameExplicit;

  /// Software name declared in NIP-11.
  final String software;

  /// Software version declared in NIP-11.
  final String version;

  /// Relay description declared in NIP-11.
  final String description;

  /// Whether [description] was explicitly written in
  /// relay.toml; see [nameExplicit].
  final bool descriptionExplicit;

  /// Relay profile icon URL (NIP-11 `icon`); declared only
  /// when configured. NIP-86 changeicon / changedescription
  /// override these values at runtime while the relay runs.
  final String? iconUrl;

  /// Banner URL (NIP-11 `banner`), declared only when set.
  final String? bannerUrl;

  /// Contact (NIP-11 `contact`), declared only when set.
  final String? contact;

  /// Public relay URL as configured, if any.
  final String? publicUrl;

  /// Admin pubkeys (hex) allowed to manage the relay.
  final Set<String> admins;

  /// Minimum proof-of-work difficulty (NIP-13) required.
  final int minPow;

  /// WebSocket isolates (`ws_workers` under `[server]`):
  /// total isolates listening on the relay port, main
  /// included. Default 8. The runtime caps it to the
  /// available cores and falls back to 1 (main only, the
  /// classic behavior) when the database is in memory or
  /// encrypted; the configured value itself does not
  /// change. 0 or 1 disables the extra WS isolates.
  /// Each extra isolate accepts and serves its own
  /// clients (REQ/COUNT/NEG/AUTH, broadcast delivery)
  /// over a read-only SQLite connection; EVENT writes
  /// stay on the single writer, the main isolate
  /// (ws_workers.dart).
  final int wsWorkers;

  /// SQL reader isolates (`sql_reader_workers` under
  /// `[server]`): isolates running cold REQ queries on
  /// read-only SQLite connections (reader_pool.dart).
  /// Default 0 = disabled: the WS isolates (or the
  /// single main isolate) read SQL themselves, and a
  /// separate reader pool would only spend memory.
  /// The code stays; writing e.g. sql_reader_workers
  /// = 8 in relay.toml turns it back on, capped to the
  /// available cores at runtime without changing the
  /// configured value.
  final int sqlReaderWorkers;

  /// Whether sql_reader_workers was explicitly written
  /// in relay.toml. Kept for diagnostics/startup text.
  final bool sqlReaderWorkersExplicit;

  // [cache] — MB per type, LRU eviction by estimated bytes
  // (cache_lru.dart).
  /// MB for the verification caches, split between
  /// signatures (1/2), delegation tokens (1/4) and pubkey
  /// points per isolate (1/4).
  final int verificationCacheMb;

  /// MB for the NIP-29 group caches.
  final int groupsCacheMb;

  /// MB for the count caches.
  final int countsCacheMb;

  /// MB for the hot REQ result cache (sqlite_queries.dart).
  final int queriesCacheMb;

  /// MB for the cuckoo filters of known event ids and
  /// banned pubkeys (cuckoo_filter.dart), split evenly.
  final int cuckooCacheMb;

  /// MB for the prepared-statement caches.
  final int preparedCacheMb;

  /// Output queue MB per connection (not a shared cache:
  /// each slow connection holds up to this much).
  final int outputQueueMb;

  /// SQLite page cache MB (PRAGMA cache_size).
  final int sqliteCacheMb;

  // [limits]
  /// Maximum accepted message size in bytes.
  final int maxMessage;

  /// Maximum subscriptions per connection.
  final int maxSubscriptions;

  /// Maximum filters per subscription.
  final int maxFilters;

  /// Maximum values in one filter field.
  final int maxFilterValues;

  /// Maximum `limit` a filter may ask for.
  final int maxLimit;

  /// Maximum tags per event.
  final int maxTags;

  /// Maximum authenticated pubkeys per connection.
  final int maxAuthenticatedPerConnection;

  /// Maximum simultaneous connections from one IP.
  final int maxConnectionsPerIp;

  /// Maximum simultaneous connections overall.
  final int maxConnections;

  /// Message burst allowance per connection.
  final int messageBurst;

  /// Sustained messages per second per connection.
  final int messagesPerSecond;

  /// Global WS upgrade burst (`total_upgrade_burst` under
  /// `[limits]`): tokens in the bucket that bounds
  /// handshake churn rotating IPs, where each new IP
  /// brings its whole per-IP burst. Default 1000 = the
  /// stock total connection quota, so a mass reconnect
  /// after restarting the relay gets in at once. Raise it
  /// (with [totalUpgradesPerSecond]) when a mass
  /// reconnect or a connection benchmark needs more
  /// handshakes at once. In multi-isolate mode each
  /// shard owner holds its own bucket of this size for
  /// the IPs it owns (ws_shard.dart), so the effective
  /// total across well-spread IPs is this value times
  /// the listening isolates; one IP always lands on one
  /// owner, so a single-IP flood still sees exactly this
  /// bucket.
  final int totalUpgradeBurst;

  /// Sustained WS upgrades per second in total
  /// (`total_upgrades_per_second` under `[limits]`):
  /// refill of the [totalUpgradeBurst] bucket. Default
  /// 100. Same per-shard-owner counting as the burst.
  final int totalUpgradesPerSecond;

  /// Per-IP reconnect cooldown in seconds after a disconnect
  /// for ABUSE (full output queue, too many connections,
  /// sustained rate limit): during the wait that IP's
  /// WebSocket upgrade is rejected with 429 and Retry-After.
  /// A normal disconnect does NOT cool down: honest clients
  /// reconnect instantly. Default 0 = off
  /// (relay.example.toml shows 5).
  final int reconnectWaitSeconds;

  // [publication]
  /// Self-publication switch (NIP-65/66): false (default)
  /// publishes nothing outside; true signs and sends the
  /// relay's own 10002/30166/10166 events to
  /// [publicationRelays] every [publicationIntervalSeconds]
  /// seconds.
  final bool autoPush;

  /// Seed relays the self-publication goes to.
  final List<String> publicationRelays;

  /// Seconds between self-publication rounds.
  final int publicationIntervalSeconds;

  // [database]
  /// At-rest encryption of the SQLite file: 'none'
  /// (default, plaintext as always) or 'chacha20'
  /// (ChaCha20-Poly1305 through SQLite3MultipleCiphers).
  /// The passphrase itself is never in relay.toml: the
  /// executable reads it from the environment variable
  /// named by [databaseKeyEnv].
  final String databaseEncryption;

  /// Name of the environment variable holding the database
  /// passphrase when [databaseEncryption] is 'chacha20'.
  final String databaseKeyEnv;

  /// Pre-serialized event JSON column (`raw` under
  /// `[database]`, Spanish alias `crudo`). False (the
  /// default): replies assemble the JSON per query and
  /// nothing extra is stored. True: each event's JSON is
  /// also stored pre-serialized at insert (and backfilled
  /// once on older databases), so REQ replies read stored
  /// bytes instead of assembling them; the trade is disk,
  /// roughly doubling the events table, for the reply
  /// speed measured in sqlite_prepared.dart. Turning it
  /// back off clears the column on the next open; the
  /// file space itself is reclaimed only by a manual
  /// VACUUM.
  final bool databaseRaw;

  /// One-shot VACUUM at startup (`vacuum` under
  /// `[database]`, Spanish alias `vaciar`). False (the
  /// default): nothing runs. True: after opening and
  /// migrating, the relay runs VACUUM once to reclaim
  /// free pages (for example after turning `raw` off),
  /// then rewrites this key to false in the TOML it was
  /// loaded from ([sourcePath]) so the next start is
  /// normal. If VACUUM fails the flag stays true for a
  /// retry; if the TOML cannot be rewritten the relay
  /// warns and keeps serving.
  final bool databaseVacuum;

  /// Write-batch frame in milliseconds (`write_frame_ms`
  /// under `[database]`): validated events collect for at
  /// most this long and then commit in one SQLite
  /// transaction (write_batch.dart). 25 ms is a fixed
  /// 40 frames/s: at most 25 ms of added OK latency, and
  /// the commit cost is paid once per frame instead of
  /// once per event. 0 flushes every event immediately
  /// (the old one-transaction-per-event behavior).
  final int writeFrameMs;

  /// Write-batch size cap (`write_batch_max` under
  /// `[database]`): reaching it commits at once, without
  /// waiting for the frame. With the default frame the
  /// ceiling is 40,000 events/s in fixed rhythm.
  final int writeBatchMax;

  /// Deferred search indexing (`fts_flush_seconds` under
  /// `[database]`): stored events queue their rowid in
  /// `fts_pending` inside the write transaction and the
  /// FTS5 trigram index is fed in one batch every this
  /// many seconds (or at [ftsFlushMax] pending), instead
  /// of a trigger paying the trigram cost inside every
  /// write. The trade is search freshness: a just-stored
  /// event can miss NIP-50 `search` for up to this long
  /// (it is stored and readable by every other filter at
  /// once). 0 indexes immediately after each write, the
  /// old freshness at the old cost. Pending rows persist
  /// in the database, so a crash loses no indexing: the
  /// next open flushes them, and closing the store (or
  /// stopping the relay) flushes first.
  final int ftsFlushSeconds;

  /// Pending cap (`fts_flush_max` under `[database]`):
  /// reaching it flushes the search index at once,
  /// without waiting for [ftsFlushSeconds].
  final int ftsFlushMax;

  /// WAL checkpoint threshold in MiB (`wal_checkpoint_mb`
  /// under `[database]`): SQLite's default autocheckpoint
  /// (1,000 pages) fires inside the writer's COMMIT on
  /// almost every write batch, copying the WAL back into
  /// the database file and fsyncing on the main isolate
  /// before any OK goes out -- measured 2026-12-20 as
  /// 97% of store time on the 100k benchmark dataset,
  /// ingest ~225-276/s disk-backed against 3,414/s on
  /// tmpfs. With this threshold the autocheckpoint only
  /// fires past this many MiB of WAL and a background
  /// isolate checkpoints PASSIVE as the WAL passes it
  /// (wal_checkpoint.dart), so dirty pages coalesce and
  /// the writer never pays the copy. Durability is the
  /// same class as before (`synchronous=NORMAL` syncs at
  /// checkpoint): a power cut can lose what is still
  /// only in the WAL, never corrupt the database; a
  /// bigger threshold widens that window and crash
  /// replay. 0 restores SQLite's default autocheckpoint
  /// and no background isolate.
  final int walCheckpointMb;

  // [crypto]
  /// Native libsecp256k1 switch (`native_secp256k1` under
  /// `[crypto]`). True (default): when the prebuilt
  /// libsecp256k1 binary for this platform was downloaded
  /// and sha256-verified at build time
  /// (native_binaries.yaml, hook/build.dart), BIP-340
  /// signing and verification run in C through FFI.
  /// False, or no binary for the platform: the pure Dart
  /// curve (fixed limbs in AOT, BigInt in JIT) does the
  /// same work, slower. Either way the relay starts.
  final bool nativeSecp256k1;

  /// Native yyjson switch (`native_json` under `[crypto]`).
  /// True (default): a clean EVENT message is parsed by
  /// yyjson in C through FFI (same prebuilt binary as
  /// libsecp256k1) and the fields arrive extracted; any
  /// other message, or no binary for the platform, uses
  /// the Dart JSON parse exactly as before.
  final bool nativeJson;

  /// Path of the relay.toml this config was loaded from,
  /// when it came from a file. Used to flip one-shot keys
  /// like [databaseVacuum] back to false after they run.
  final String? sourcePath;

  // [server] experimental
  /// Experimental NIPs enabled by name from relay.toml
  /// (`experimental = ["nip-0a"]` under `[server]`, or at
  /// the top of the file), in canonical form (`0A`). Empty
  /// by default: nothing experimental is served or
  /// declared. See experimental.dart.
  final Set<String> experimentalNips;

  /// True when the experimental NIP [name] (any spelling:
  /// `nip-0a`, `0A`) is enabled in relay.toml.
  bool experimentalEnabled(String name) {
    final canonical = normalizeExperimentalName(name);
    return canonical != null && experimentalNips.contains(canonical);
  }

  // [server] private
  /// Private-events switch (`private` under `[server]`,
  /// Spanish alias `privado`). True (default): private
  /// kinds (DMs, gift wraps, app data, drafts, remote
  /// signing, wallet) are served, counted, reconciled and
  /// broadcast only to their authenticated (NIP-42)
  /// owner/recipient, and app data/drafts/protected
  /// events are accepted only from their authenticated
  /// author. False: private kinds behave like public
  /// ones, served and accepted without AUTH, like relays
  /// that do not gate them. That is for development and
  /// fair benchmarking (`ndart --dev` forces it); a
  /// public relay should keep it true, because anyone
  /// can then read who receives private events and when.
  final bool privateEvents;

  /// Development mode, set ONLY by the executable's
  /// `--dev` flag (never from relay.toml: there is no
  /// TOML key for it, so a production config file cannot
  /// turn it on by accident). It implies
  /// [privateEvents] = false and additionally relaxes
  /// exactly one validation: a gift wrap (1059/21059)
  /// whose content is not a valid NIP-44 v2 payload is
  /// accepted and stored anyway, so benchmark datasets
  /// with synthetic wraps (Magnitude's relay-bench
  /// generates 1059 content that is not real NIP-44)
  /// measure fanout/vector/count/neg over stored data
  /// instead of empty replies. Everything else is
  /// validated as always: signature and id, the `p`
  /// recipient shape, and every other NIP rule.
  /// `private = false` in relay.toml alone does NOT
  /// relax any validation. Local benchmarks only, never
  /// a public relay.
  final bool devMode;

  // [moderation]
  /// Pubkeys (hex) banned from relay.toml: the inline
  /// `banned_pubkeys` list joined with the `banlist` text
  /// file when declared (see banlist.dart), loaded into
  /// the NIP-86 banpubkey list at startup (session.dart).
  /// Entries may be written as npub or hex in the file.
  final Set<String> bannedPubkeys;

  /// Event ids (hex) banned from relay.toml, loaded into
  /// the NIP-86 banevent list at startup. Entries may be
  /// written as note or hex in the file.
  final Set<String> bannedEvents;

  /// Event kinds disallowed from relay.toml, loaded into
  /// the NIP-86 disallowkind list at startup.
  final Set<int> disallowedKinds;

  /// True when the database file must be opened encrypted.
  bool get databaseEncrypted => databaseEncryption == 'chacha20';

  /// The effective public URL: the configured server url
  /// as-is. Empty or absent means not configured (null).
  String? effectivePublicUrl(int port) {
    final explicit = publicUrl?.trim();
    return (explicit == null || explicit.isEmpty) ? null : explicit;
  }

  static const _mb = 1024 * 1024;

  /// Byte budget for the signature cache (half of the
  /// verification MB).
  int get signatureBytes => verificationCacheMb * _mb ~/ 2;

  /// Byte budget for the delegation-token cache (a quarter
  /// of the verification MB).
  int get bytesTokens => verificationCacheMb * _mb ~/ 4;

  /// Byte budget for the pubkey-point cache (a quarter of
  /// the verification MB).
  int get pointBytes => verificationCacheMb * _mb ~/ 4;

  /// Byte budget for the group caches.
  int get groupBytes => groupsCacheMb * _mb;

  /// Byte budget for the count caches.
  int get countBytes => countsCacheMb * _mb;

  /// Byte budget for the hot REQ result cache.
  int get queryCacheBytes => queriesCacheMb * _mb;

  /// Byte budget of each cuckoo filter (ids, banned).
  int get cuckooBytes => cuckooCacheMb * _mb ~/ 2;

  /// Byte budget for the prepared-statement caches.
  int get preparedBytes => preparedCacheMb * _mb;

  /// Output queue byte budget per connection.
  int get outputQueueBytes => outputQueueMb * _mb;

  /// SQLite page cache size in KiB.
  int get sqliteCacheKiB => sqliteCacheMb * 1024;

  /// Sum of the shared cache budgets in MB (without the
  /// per-connection queue), for reporting the total at
  /// startup.
  int get totalCacheMb =>
      verificationCacheMb +
      groupsCacheMb +
      countsCacheMb +
      queriesCacheMb +
      cuckooCacheMb +
      preparedCacheMb +
      sqliteCacheMb;

  /// Returns a copy with the given fields replaced; fields
  /// left null keep their current value.
  RelayConfig copyWith({
    String? engine,
    String? name,
    bool? nameExplicit,
    String? software,
    String? version,
    String? description,
    bool? descriptionExplicit,
    String? iconUrl,
    String? bannerUrl,
    String? contact,
    String? publicUrl,
    Set<String>? admins,
    int? minPow,
    int? wsWorkers,
    int? sqlReaderWorkers,
    bool? sqlReaderWorkersExplicit,
    int? verificationCacheMb,
    int? groupsCacheMb,
    int? countsCacheMb,
    int? queriesCacheMb,
    int? cuckooCacheMb,
    int? preparedCacheMb,
    int? outputQueueMb,
    int? sqliteCacheMb,
    int? maxMessage,
    int? maxSubscriptions,
    int? maxFilters,
    int? maxFilterValues,
    int? maxLimit,
    int? maxTags,
    int? maxAuthenticatedPerConnection,
    int? maxConnectionsPerIp,
    int? maxConnections,
    int? messageBurst,
    int? messagesPerSecond,
    int? totalUpgradeBurst,
    int? totalUpgradesPerSecond,
    int? reconnectWaitSeconds,
    bool? autoPush,
    List<String>? publicationRelays,
    int? publicationIntervalSeconds,
    String? databaseEncryption,
    String? databaseKeyEnv,
    bool? databaseRaw,
    bool? databaseVacuum,
    int? writeFrameMs,
    int? writeBatchMax,
    int? ftsFlushSeconds,
    int? ftsFlushMax,
    int? walCheckpointMb,
    bool? nativeSecp256k1,
    bool? nativeJson,
    String? sourcePath,
    Set<String>? experimentalNips,
    bool? privateEvents,
    bool? devMode,
    Set<String>? bannedPubkeys,
    Set<String>? bannedEvents,
    Set<int>? disallowedKinds,
  }) => RelayConfig(
    engine: engine ?? this.engine,
    name: name ?? this.name,
    nameExplicit: nameExplicit ?? this.nameExplicit,
    software: software ?? this.software,
    version: version ?? this.version,
    description: description ?? this.description,
    descriptionExplicit: descriptionExplicit ?? this.descriptionExplicit,
    iconUrl: iconUrl ?? this.iconUrl,
    bannerUrl: bannerUrl ?? this.bannerUrl,
    contact: contact ?? this.contact,
    publicUrl: publicUrl ?? this.publicUrl,
    admins: admins ?? this.admins,
    minPow: minPow ?? this.minPow,
    wsWorkers: wsWorkers ?? this.wsWorkers,
    sqlReaderWorkers: sqlReaderWorkers ?? this.sqlReaderWorkers,
    sqlReaderWorkersExplicit:
        sqlReaderWorkersExplicit ?? this.sqlReaderWorkersExplicit,
    verificationCacheMb: verificationCacheMb ?? this.verificationCacheMb,
    groupsCacheMb: groupsCacheMb ?? this.groupsCacheMb,
    countsCacheMb: countsCacheMb ?? this.countsCacheMb,
    queriesCacheMb: queriesCacheMb ?? this.queriesCacheMb,
    cuckooCacheMb: cuckooCacheMb ?? this.cuckooCacheMb,
    preparedCacheMb: preparedCacheMb ?? this.preparedCacheMb,
    outputQueueMb: outputQueueMb ?? this.outputQueueMb,
    sqliteCacheMb: sqliteCacheMb ?? this.sqliteCacheMb,
    maxMessage: maxMessage ?? this.maxMessage,
    maxSubscriptions: maxSubscriptions ?? this.maxSubscriptions,
    maxFilters: maxFilters ?? this.maxFilters,
    maxFilterValues: maxFilterValues ?? this.maxFilterValues,
    maxLimit: maxLimit ?? this.maxLimit,
    maxTags: maxTags ?? this.maxTags,
    maxAuthenticatedPerConnection:
        maxAuthenticatedPerConnection ?? this.maxAuthenticatedPerConnection,
    maxConnectionsPerIp: maxConnectionsPerIp ?? this.maxConnectionsPerIp,
    maxConnections: maxConnections ?? this.maxConnections,
    messageBurst: messageBurst ?? this.messageBurst,
    messagesPerSecond: messagesPerSecond ?? this.messagesPerSecond,
    totalUpgradeBurst: totalUpgradeBurst ?? this.totalUpgradeBurst,
    totalUpgradesPerSecond:
        totalUpgradesPerSecond ?? this.totalUpgradesPerSecond,
    reconnectWaitSeconds: reconnectWaitSeconds ?? this.reconnectWaitSeconds,
    autoPush: autoPush ?? this.autoPush,
    publicationRelays: publicationRelays ?? this.publicationRelays,
    publicationIntervalSeconds:
        publicationIntervalSeconds ?? this.publicationIntervalSeconds,
    databaseEncryption: databaseEncryption ?? this.databaseEncryption,
    databaseKeyEnv: databaseKeyEnv ?? this.databaseKeyEnv,
    databaseRaw: databaseRaw ?? this.databaseRaw,
    databaseVacuum: databaseVacuum ?? this.databaseVacuum,
    writeFrameMs: writeFrameMs ?? this.writeFrameMs,
    writeBatchMax: writeBatchMax ?? this.writeBatchMax,
    ftsFlushSeconds: ftsFlushSeconds ?? this.ftsFlushSeconds,
    ftsFlushMax: ftsFlushMax ?? this.ftsFlushMax,
    walCheckpointMb: walCheckpointMb ?? this.walCheckpointMb,
    nativeSecp256k1: nativeSecp256k1 ?? this.nativeSecp256k1,
    nativeJson: nativeJson ?? this.nativeJson,
    sourcePath: sourcePath ?? this.sourcePath,
    experimentalNips: experimentalNips ?? this.experimentalNips,
    privateEvents: privateEvents ?? this.privateEvents,
    devMode: devMode ?? this.devMode,
    bannedPubkeys: bannedPubkeys ?? this.bannedPubkeys,
    bannedEvents: bannedEvents ?? this.bannedEvents,
    disallowedKinds: disallowedKinds ?? this.disallowedKinds,
  );

  /// The process configuration (file plus environment),
  /// loaded once. The per-isolate static caches (signatures,
  /// tokens, points) use it; everything else receives the
  /// config through its constructor.
  static final current = load().$1;

  /// Loads relay.toml and applies the environment on top.
  /// Path resolution: explicit, then RELAY_CONFIG, then
  /// ./relay.toml, then next to the executable, then the
  /// executable's parent folder (the bin/ + root layout of
  /// the Windows zip; see config_path.dart). Returns the
  /// config and the
  /// warnings (invalid file, unknown keys, out-of-range
  /// values); it never throws.
  static (RelayConfig, List<String>) load({
    String? path,
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    final warnings = <String>[];
    var config = const RelayConfig();
    final configPath = resolveConfigPath(
      explicitPath: path,
      environment: env,
      currentDirectory: Directory.current.path,
      executablePath: Platform.resolvedExecutable,
      exists: (r) => File(r).existsSync(),
    );
    final file = File(configPath);
    if (file.existsSync()) {
      try {
        final table = parseToml(file.readAsStringSync());
        config = _fromTable(
          _normalizeTable(table),
          warnings,
          baseDir: file.parent.path,
        ).copyWith(sourcePath: configPath);
      } on FormatException catch (e) {
        warnings.add('$configPath is invalid (${e.message}); using defaults');
      } catch (e) {
        warnings.add('could not read $configPath ($e); using defaults');
      }
    } else if (path != null || (env['RELAY_CONFIG'] ?? '').isNotEmpty) {
      warnings.add('$configPath does not exist; using defaults');
    }
    config = _fromEnvironment(config, env, warnings);
    return (config, warnings);
  }

  /// Spanish keys from ndart 0.0.1 are accepted as aliases so
  /// an existing relay.toml keeps working. English wins when
  /// both spellings of a key (or section) are present.
  static Map<String, Map<String, Object?>> _normalizeTable(
    Map<String, Map<String, Object?>> table,
  ) {
    const sections = {
      'servidor': 'server',
      'limites': 'limits',
      'publicacion': 'publication',
      'base_de_datos': 'database',
      'moderacion': 'moderation',
      // Magnitude Relay spelling: [policy] banlist = "...".
      'policy': 'moderation',
    };
    const keys = {
      'server': {
        'nombre': 'name',
        'descripcion': 'description',
        'icono_url': 'icon_url',
        'contacto': 'contact',
        'pow_minimo': 'min_pow',
        'experimentales': 'experimental',
        'privado': 'private',
      },
      'cache': {
        'verificacion_mb': 'verification_mb',
        'grupos_mb': 'groups_mb',
        'conteos_mb': 'counts_mb',
        'consultas_mb': 'queries_mb',
        'cuckoo_mb': 'cuckoo_mb',
        'preparadas_mb': 'prepared_mb',
        'cola_salida_mb': 'output_queue_mb',
      },
      'limits': {
        'max_mensaje': 'max_message',
        'max_suscripciones': 'max_subscriptions',
        'max_filtros': 'max_filters',
        'max_valores_filtro': 'max_filter_values',
        'max_autenticados_por_conexion': 'max_authenticated_per_connection',
        'max_conexiones_por_ip': 'max_connections_per_ip',
        'max_conexiones': 'max_connections',
        'rafaga_mensajes': 'message_burst',
        'mensajes_por_segundo': 'messages_per_second',
        'reconexion_espera_segundos': 'reconnect_wait_seconds',
      },
      'publication': {'intervalo_segundos': 'interval_seconds'},
      'database': {
        'cifrado': 'encryption',
        'clave_entorno': 'key_env',
        'crudo': 'raw',
        'vaciar': 'vacuum',
      },
      'moderation': {
        'pubkeys_baneadas': 'banned_pubkeys',
        'baneados': 'banned_pubkeys',
        'eventos_baneados': 'banned_events',
        'kinds_no_permitidos': 'disallowed_kinds',
        'lista_baneados': 'banlist',
      },
      '': {'experimentales': 'experimental'},
    };
    final output = <String, Map<String, Object?>>{};
    // Aliases first, English last so English wins.
    for (final aliasOnly in [true, false]) {
      table.forEach((section, values) {
        final isAlias = sections.containsKey(section);
        if (isAlias != aliasOnly) return;
        final target = sections[section] ?? section;
        final targetValues = output.putIfAbsent(target, () => {});
        values.forEach((key, value) {
          final targetKey = keys[target]?[key] ?? key;
          if (aliasOnly || targetKey == key) {
            targetValues[targetKey] = value;
          } else if (!targetValues.containsKey(targetKey)) {
            targetValues[targetKey] = value;
          }
        });
      });
    }
    return output;
  }

  static RelayConfig _fromTable(
    Map<String, Map<String, Object?>> table,
    List<String> warnings, {
    required String baseDir,
  }) {
    var c = const RelayConfig();
    int intValue(
      String section,
      String key,
      int fallback, {
      int min = 0,
      int? max,
    }) {
      final v = table[section]?[key];
      if (v == null) return fallback;
      if (v is! int || v < min || (max != null && v > max)) {
        warnings.add(
          '[$section] $key=$v is invalid (integer '
          '${max == null ? '>= $min' : 'entre $min y $max'}); '
          'using $fallback',
        );
        return fallback;
      }
      return v;
    }

    String textValue(String section, String key, String fallback) {
      final v = table[section]?[key];
      if (v == null) return fallback;
      if (v is! String || v.isEmpty) {
        warnings.add(
          '[$section] $key is invalid (non-empty text); using $fallback',
        );
        return fallback;
      }
      return v;
    }

    // True when the key was written with a valid value
    // (the table is already alias-normalized, so the
    // Spanish spellings count too).
    bool textExplicit(String section, String key) {
      final v = table[section]?[key];
      return v is String && v.isNotEmpty;
    }

    String? urlHttp(String key) {
      final v = table['server']?[key];
      // Empty means not configured (as in the example):
      // stay silent, no warning.
      if (v == null || (v is String && v.trim().isEmpty)) return null;
      final uri = v is String ? Uri.tryParse(v) : null;
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        warnings.add('[server] $key="$v" is not an http(s) URL; ignoring it');
        return null;
      }
      return v as String;
    }

    bool boolValue(String section, String key, bool fallback) {
      final v = table[section]?[key];
      if (v == null) return fallback;
      if (v is! bool) {
        warnings.add(
          '[$section] $key=$v is invalid (true/false); '
          'using $fallback',
        );
        return fallback;
      }
      return v;
    }

    String? optionalText(String section, String key) {
      final v = table[section]?[key];
      if (v == null || (v is String && v.isEmpty)) return null;
      if (v is! String) {
        warnings.add('[$section] $key is invalid (text); ignoring it');
        return null;
      }
      return v;
    }

    List<String> seedRelays() {
      final v = table['publication']?['relays'];
      if (v == null) return c.publicationRelays;
      if (v is! List) {
        warnings.add(
          '[publication] relays is invalid (list of '
          'strings); ignoring it',
        );
        return c.publicationRelays;
      }
      final validRelays = <String>[];
      for (final r in v.whereType<String>()) {
        final uri = Uri.tryParse(r);
        if (uri != null &&
            (uri.scheme == 'ws' || uri.scheme == 'wss') &&
            uri.host.isNotEmpty) {
          if (!validRelays.contains(r)) validRelays.add(r);
        } else {
          warnings.add(
            '[publication] seed relay "$r" is not a ws(s) URL; '
            'ignoring it',
          );
        }
      }
      return validRelays;
    }

    String engineSetting() {
      final v = table['engine']?['name'];
      if (v == null) return c.engine;
      if (v is String) {
        final normalized = v.trim().toLowerCase();
        if (normalized == 'nostr+c' || normalized == 'dart') {
          return normalized;
        }
      }
      warnings.add(
        '[engine] name="$v" is invalid '
        '(nostr+c/dart); using ${c.engine}',
      );
      return c.engine;
    }

    String encryptionSetting() {
      final v = table['database']?['encryption'];
      if (v == null) return c.databaseEncryption;
      if (v is String && (v == 'none' || v == 'chacha20')) return v;
      warnings.add(
        '[database] encryption="$v" is invalid '
        '(none/chacha20); using ${c.databaseEncryption}',
      );
      return c.databaseEncryption;
    }

    Set<String> experimental() {
      // Under [server], or at the top of the file before any
      // section; [server] wins when both are present.
      final v = table['server']?['experimental'] ?? table['']?['experimental'];
      if (v == null) return c.experimentalNips;
      if (v is! List) {
        warnings.add(
          'experimental is invalid (list of strings, '
          'e.g. experimental = ["nip-0a"]); ignoring it',
        );
        return c.experimentalNips;
      }
      final enabled = <String>{};
      for (final raw in v) {
        final canonical = raw is String ? normalizeExperimentalName(raw) : null;
        if (canonical == null || !knownExperimentalNips.contains(canonical)) {
          warnings.add(
            'experimental "$raw" is unknown; ignoring it '
            '(known: ${knownExperimentalNips.map((n) => 'nip-${n.toLowerCase()}').join(', ')})',
          );
        } else {
          enabled.add(canonical);
        }
      }
      return enabled;
    }

    Set<String> moderationIds(String key, String bech32Type) {
      final v = table['moderation']?[key];
      if (v == null) return const {};
      if (v is! List) {
        warnings.add(
          '[moderation] $key is invalid (list of '
          '$bech32Type or hex strings); ignoring it',
        );
        return const {};
      }
      final ids = <String>{};
      for (final raw in v) {
        final hex = raw is String
            ? normalizeModerationId(raw, bech32Type)
            : null;
        if (hex == null) {
          warnings.add(
            '[moderation] $key entry "$raw" is not a valid '
            '$bech32Type or 64-char hex; ignoring it',
          );
        } else {
          ids.add(hex);
        }
      }
      return ids;
    }

    Set<int> moderationKinds() {
      final v = table['moderation']?['disallowed_kinds'];
      if (v == null) return const {};
      if (v is! List) {
        warnings.add(
          '[moderation] disallowed_kinds is invalid '
          '(list of integers); ignoring it',
        );
        return const {};
      }
      final kinds = <int>{};
      for (final raw in v) {
        final kind = raw is int ? raw : int.tryParse('$raw');
        if (kind == null || kind < 0 || kind > 100000) {
          warnings.add(
            '[moderation] disallowed_kinds entry "$raw" is '
            'not a valid kind; ignoring it',
          );
        } else {
          kinds.add(kind);
        }
      }
      return kinds;
    }

    Set<String> banlistIds() {
      final v = table['moderation']?['banlist'];
      if (v == null) return const {};
      if (v is! String || v.trim().isEmpty) {
        warnings.add(
          '[moderation] banlist is invalid (path to a '
          'text file, one npub or hex per line); ignoring it',
        );
        return const {};
      }
      final declared = v.trim();
      // A relative path resolves against the folder holding
      // relay.toml, not the working directory: the file the
      // operator sees next to the config is the one read.
      final path = File(declared).isAbsolute
          ? declared
          : '$baseDir${Platform.pathSeparator}$declared';
      return loadBanlistFile(path, warnings);
    }

    final rawAdmins = table['server']?['admins'];
    c = c.copyWith(
      engine: engineSetting(),
      name: textValue('server', 'name', c.name),
      nameExplicit: textExplicit('server', 'name'),
      software: textValue('server', 'software', c.software),
      version: textValue('server', 'version', c.version),
      description: textValue('server', 'description', c.description),
      descriptionExplicit: textExplicit('server', 'description'),
      iconUrl: urlHttp('icon_url'),
      bannerUrl: urlHttp('banner_url'),
      contact: table['server']?['contact'] is String
          ? table['server']!['contact'] as String
          : c.contact,
      // An empty url means not configured.
      publicUrl: optionalText('server', 'url') ?? c.publicUrl,
      admins: rawAdmins is List
          ? rawAdmins.whereType<String>().toSet()
          : c.admins,
      minPow: intValue('server', 'min_pow', c.minPow),
      wsWorkers: intValue('server', 'ws_workers', c.wsWorkers, max: 64),
      sqlReaderWorkers: intValue(
        'server',
        'sql_reader_workers',
        c.sqlReaderWorkers,
        max: 64,
      ),
      sqlReaderWorkersExplicit:
          table['server']?.containsKey('sql_reader_workers') ?? false,
      verificationCacheMb: intValue(
        'cache',
        'verification_mb',
        c.verificationCacheMb,
        min: 1,
      ),
      groupsCacheMb: intValue('cache', 'groups_mb', c.groupsCacheMb, min: 1),
      countsCacheMb: intValue('cache', 'counts_mb', c.countsCacheMb, min: 1),
      queriesCacheMb: intValue('cache', 'queries_mb', c.queriesCacheMb, min: 1),
      cuckooCacheMb: intValue('cache', 'cuckoo_mb', c.cuckooCacheMb, min: 1),
      preparedCacheMb: intValue(
        'cache',
        'prepared_mb',
        c.preparedCacheMb,
        min: 1,
      ),
      outputQueueMb: intValue(
        'cache',
        'output_queue_mb',
        c.outputQueueMb,
        min: 1,
      ),
      sqliteCacheMb: intValue('cache', 'sqlite_mb', c.sqliteCacheMb, min: 1),
      maxMessage: intValue('limits', 'max_message', c.maxMessage, min: 1024),
      maxSubscriptions: intValue(
        'limits',
        'max_subscriptions',
        c.maxSubscriptions,
        min: 1,
      ),
      maxFilters: intValue('limits', 'max_filters', c.maxFilters, min: 1),
      maxFilterValues: intValue(
        'limits',
        'max_filter_values',
        c.maxFilterValues,
        min: 1,
      ),
      maxLimit: intValue('limits', 'max_limit', c.maxLimit, min: 1),
      maxTags: intValue('limits', 'max_tags', c.maxTags, min: 1),
      maxAuthenticatedPerConnection: intValue(
        'limits',
        'max_authenticated_per_connection',
        c.maxAuthenticatedPerConnection,
        min: 1,
      ),
      maxConnectionsPerIp: intValue(
        'limits',
        'max_connections_per_ip',
        c.maxConnectionsPerIp,
        min: 1,
      ),
      maxConnections: intValue(
        'limits',
        'max_connections',
        c.maxConnections,
        min: 1,
      ),
      messageBurst: intValue('limits', 'message_burst', c.messageBurst, min: 1),
      messagesPerSecond: intValue(
        'limits',
        'messages_per_second',
        c.messagesPerSecond,
        min: 1,
      ),
      totalUpgradeBurst: intValue(
        'limits',
        'total_upgrade_burst',
        c.totalUpgradeBurst,
        min: 1,
      ),
      totalUpgradesPerSecond: intValue(
        'limits',
        'total_upgrades_per_second',
        c.totalUpgradesPerSecond,
        min: 1,
      ),
      reconnectWaitSeconds: intValue(
        'limits',
        'reconnect_wait_seconds',
        c.reconnectWaitSeconds,
      ),
      autoPush: boolValue('publication', 'auto_push', c.autoPush),
      publicationRelays: seedRelays(),
      publicationIntervalSeconds: intValue(
        'publication',
        'interval_seconds',
        c.publicationIntervalSeconds,
        min: 1,
      ),
      databaseEncryption: encryptionSetting(),
      databaseKeyEnv: textValue('database', 'key_env', c.databaseKeyEnv),
      databaseRaw: boolValue('database', 'raw', c.databaseRaw),
      databaseVacuum: boolValue('database', 'vacuum', c.databaseVacuum),
      writeFrameMs: intValue(
        'database',
        'write_frame_ms',
        c.writeFrameMs,
        max: 60000,
      ),
      writeBatchMax: intValue(
        'database',
        'write_batch_max',
        c.writeBatchMax,
        min: 1,
        max: 100000,
      ),
      ftsFlushSeconds: intValue(
        'database',
        'fts_flush_seconds',
        c.ftsFlushSeconds,
        max: 3600,
      ),
      ftsFlushMax: intValue(
        'database',
        'fts_flush_max',
        c.ftsFlushMax,
        min: 1,
        max: 1000000,
      ),
      walCheckpointMb: intValue(
        'database',
        'wal_checkpoint_mb',
        c.walCheckpointMb,
        max: 65536,
      ),
      nativeSecp256k1: boolValue(
        'crypto',
        'native_secp256k1',
        c.nativeSecp256k1,
      ),
      nativeJson: boolValue('crypto', 'native_json', c.nativeJson),
      experimentalNips: experimental(),
      privateEvents: boolValue('server', 'private', c.privateEvents),
      bannedPubkeys: {
        ...moderationIds('banned_pubkeys', 'npub'),
        ...banlistIds(),
      },
      bannedEvents: moderationIds('banned_events', 'note'),
      disallowedKinds: moderationKinds(),
    );
    const knownKeys = {
      'engine': {'name'},
      'server': {
        'name',
        'software',
        'version',
        'description',
        'icon_url',
        'banner_url',
        'contact',
        'url',
        'admins',
        'min_pow',
        'ws_workers',
        'sql_reader_workers',
        'experimental',
        'private',
      },
      '': {'experimental'},
      'cache': {
        'verification_mb',
        'groups_mb',
        'counts_mb',
        'queries_mb',
        'cuckoo_mb',
        'prepared_mb',
        'output_queue_mb',
        'sqlite_mb',
      },
      'limits': {
        'max_message',
        'max_subscriptions',
        'max_filters',
        'max_filter_values',
        'max_limit',
        'max_tags',
        'max_authenticated_per_connection',
        'max_connections_per_ip',
        'max_connections',
        'message_burst',
        'messages_per_second',
        'total_upgrade_burst',
        'total_upgrades_per_second',
        'reconnect_wait_seconds',
      },
      'publication': {'auto_push', 'relays', 'interval_seconds'},
      'database': {
        'encryption',
        'key_env',
        'raw',
        'vacuum',
        'write_frame_ms',
        'write_batch_max',
        'fts_flush_seconds',
        'fts_flush_max',
        'wal_checkpoint_mb',
      },
      'crypto': {'native_secp256k1', 'native_json'},
      'moderation': {
        'banned_pubkeys',
        'banned_events',
        'disallowed_kinds',
        'banlist',
      },
    };
    // Sections owned by an embedding layer (xlbit's [cli]
    // and [red]) are not the engine's business: ignore them
    // silently instead of warning on every startup.
    const foreignSections = {'cli', 'red'};
    table.forEach((section, keys) {
      if (foreignSections.contains(section)) return;
      for (final key in keys.keys) {
        if (!(knownKeys[section]?.contains(key) ?? false)) {
          warnings.add('[$section] $key is unknown; ignoring it');
        }
      }
    });
    return c;
  }

  /// The environment overrides the TOML (the usual
  /// variables), and RELAY_RAM_MB remains as a shortcut: it
  /// splits that total among the caches in the proportion
  /// of the defaults.
  static RelayConfig _fromEnvironment(
    RelayConfig c,
    Map<String, String> env,
    List<String> warnings,
  ) {
    final ramMb = int.tryParse(env['RELAY_RAM_MB'] ?? '');
    if (env.containsKey('RELAY_RAM_MB') && ramMb == null) {
      warnings.add(
        'RELAY_RAM_MB="${env['RELAY_RAM_MB']}" is not an '
        'integer; ignoring it',
      );
    }
    if (ramMb != null) {
      final total = ramMb.clamp(16, 65536);
      const base = RelayConfig();
      int share(int mb) =>
          (total * mb / base.totalCacheMb).round().clamp(1, 65536);
      c = c.copyWith(
        verificationCacheMb: share(base.verificationCacheMb),
        groupsCacheMb: share(base.groupsCacheMb),
        countsCacheMb: share(base.countsCacheMb),
        queriesCacheMb: share(base.queriesCacheMb),
        cuckooCacheMb: share(base.cuckooCacheMb),
        preparedCacheMb: share(base.preparedCacheMb),
        sqliteCacheMb: share(base.sqliteCacheMb),
        outputQueueMb: (total / 32).round().clamp(1, 64),
      );
    }
    int? envInt(String key) {
      final raw = env[key];
      if (raw == null) return null;
      final v = int.tryParse(raw);
      if (v == null) {
        warnings.add('$key="$raw" is not an integer; ignoring it');
      }
      return v;
    }

    int? envPositiveInt(String key) {
      final v = envInt(key);
      if (v != null && v < 1) {
        warnings.add('$key="$v" is invalid (integer >= 1); ignoring it');
        return null;
      }
      return v;
    }

    final queueBytes = envInt('RELAY_COLA_SALIDA_BYTES');
    final autoPushEnv = switch (env['RELAY_AUTO_PUSH']) {
      null => null,
      'true' || '1' => true,
      'false' || '0' => false,
      final other => () {
        warnings.add(
          'RELAY_AUTO_PUSH="$other" is not true/false; '
          'ignoring it',
        );
        return null;
      }(),
    };
    final engineEnv = switch (env['NDART_ENGINE']?.trim().toLowerCase()) {
      null => null,
      'nostr+c' || 'dart' => env['NDART_ENGINE']!.trim().toLowerCase(),
      final other => () {
        warnings.add(
          'NDART_ENGINE="$other" is invalid '
          '(nostr+c/dart); ignoring it',
        );
        return null;
      }(),
    };
    return c.copyWith(
      engine: engineEnv ?? c.engine,
      publicUrl: env['RELAY_URL'] ?? c.publicUrl,
      admins: env.containsKey('RELAY_ADMINS')
          ? env['RELAY_ADMINS']!.split(',').where((a) => a.isNotEmpty).toSet()
          : c.admins,
      minPow: envInt('RELAY_MIN_POW') ?? c.minPow,
      totalUpgradeBurst:
          envPositiveInt('RELAY_TOTAL_UPGRADE_BURST') ?? c.totalUpgradeBurst,
      totalUpgradesPerSecond:
          envPositiveInt('RELAY_TOTAL_UPGRADES_PER_SECOND') ??
          c.totalUpgradesPerSecond,
      outputQueueMb: queueBytes == null
          ? c.outputQueueMb
          : (queueBytes / _mb).ceil().clamp(1, 65536),
      autoPush: autoPushEnv ?? c.autoPush,
      publicationRelays: env.containsKey('RELAY_PUBLICACION_RELAYS')
          ? env['RELAY_PUBLICACION_RELAYS']!
                .split(',')
                .where((r) => r.isNotEmpty)
                .toList()
          : c.publicationRelays,
      publicationIntervalSeconds:
          envInt('RELAY_PUBLICACION_INTERVALO') ?? c.publicationIntervalSeconds,
    );
  }
}

/// Small TOML parser for the relay.toml subset: sections,
/// `key = value` with integers, booleans, double- or
/// single-quoted strings and string lists; `#` comments
/// outside strings. Anything else is a FormatException
/// carrying the line number.
Map<String, Map<String, Object?>> parseToml(String textValue) {
  final table = <String, Map<String, Object?>>{};
  var section = '';
  final lines = textValue.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = _stripComment(lines[i]).trim();
    if (line.isEmpty) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      section = line.substring(1, line.length - 1).trim();
      if (section.isEmpty) {
        throw FormatException('línea ${i + 1}: sección vacía');
      }
      table.putIfAbsent(section, () => {});
      continue;
    }
    final equals = line.indexOf('=');
    if (equals <= 0) {
      throw FormatException('línea ${i + 1}: esperaba clave = valor');
    }
    final key = line.substring(0, equals).trim();
    final raw = line.substring(equals + 1).trim();
    table.putIfAbsent(section, () => {})[key] = _tomlValue(raw, i + 1);
  }
  return table;
}

String _stripComment(String line) {
  var inString = false;
  var quote = '';
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (inString) {
      if (ch == quote && (i == 0 || line[i - 1] != '\\')) inString = false;
    } else if (ch == '"' || ch == "'") {
      inString = true;
      quote = ch;
    } else if (ch == '#') {
      return line.substring(0, i);
    }
  }
  return line;
}

Object? _tomlValue(String raw, int line) {
  if (raw == 'true') return true;
  if (raw == 'false') return false;
  final intValue = int.tryParse(raw.replaceAll('_', ''));
  if (intValue != null) return intValue;
  if (raw.length >= 2 &&
      ((raw.startsWith('"') && raw.endsWith('"')) ||
          (raw.startsWith("'") && raw.endsWith("'")))) {
    return raw.substring(1, raw.length - 1);
  }
  if (raw.startsWith('[') && raw.endsWith(']')) {
    final inner = raw.substring(1, raw.length - 1).trim();
    if (inner.isEmpty) return <String>[];
    return [
      for (final share in inner.split(','))
        if (share.trim().isNotEmpty)
          switch (_tomlValue(share.trim(), line)) {
            final String s => s,
            final int n => n,
            _ => throw FormatException(
              'línea $line: la lista solo admite strings y enteros',
            ),
          },
    ];
  }
  throw FormatException('línea $line: valor no soportado: $raw');
}
