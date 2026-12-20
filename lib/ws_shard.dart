/// Per-IP admission shards for the multi-isolate relay
/// (ws_workers.dart).
///
/// Dart's shared bind lets several isolates listen on one
/// port, but the kernel picks which isolate gets each
/// connection: there is no IP affinity and a socket
/// cannot be handed to another isolate. So the per-IP
/// counters cannot simply live where the connection
/// lands. Instead every IP belongs to one shard owner by
/// a stable hash, and that owner keeps the exact count,
/// the upgrade rate bucket and the abuse cooldown for
/// its IPs in RAM. Admission asks the owner once, at
/// connect time; messages never ask anyone. The global
/// connection cap uses an estimate every isolate keeps
/// in sync with async deltas, as designed: it can be off
/// by the admissions in flight, never by a steady amount.
library;

import 'limits.dart';
import 'relay_config.dart';

/// Stable shard index of [ip] among [listeners]
/// listening isolates (0 is the main isolate). FNV-1a:
/// same IP, same owner, in every isolate and run.
int ipShard(String ip, int listeners) {
  var hash = 0x811c9dc5;
  for (final unit in ip.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash % listeners;
}

/// Admission state of one shard owner: exact per-IP
/// connection counts for the IPs it owns, their upgrade
/// rate buckets and abuse cooldowns, plus the synced
/// global estimate.
class ShardState {
  ShardState({
    required this.perIpCap,
    required this.globalCap,
    required this.reconnectWaitSeconds,
    required this.upgradeBurst,
    required this.upgradesPerSecond,
    required this.totalUpgradeBurst,
    required this.totalUpgradesPerSecond,
  }) : _globalUpgradeBucket = TokenBucket(
            burst: totalUpgradeBurst, perSecond: totalUpgradesPerSecond);

  final int perIpCap;
  final int globalCap;
  final int reconnectWaitSeconds;
  final int upgradeBurst;
  final int upgradesPerSecond;

  /// Global upgrade bucket size for the IPs this owner
  /// holds ([limits] total_upgrade_burst, default 1000):
  /// each listening isolate owns one shard, so across
  /// well-spread IPs the effective total burst is this
  /// times the listeners, while one IP (one owner) sees
  /// exactly this bucket.
  final int totalUpgradeBurst;

  /// Refill of that bucket per second ([limits]
  /// total_upgrades_per_second, default 100).
  final int totalUpgradesPerSecond;

  final _counts = <String, int>{};
  final _cooldown = <String, DateTime>{};
  final _buckets = <String, TokenBucket>{};
  final TokenBucket _globalUpgradeBucket;

  /// Synced estimate of live connections across every
  /// listening isolate (async deltas, see library doc).
  var globalEstimate = 0;

  /// Live connections of [ip] in this shard.
  int countOf(String ip) => _counts[ip] ?? 0;

  /// Decides one upgrade from [ip]. Null admits and
  /// counts it; otherwise the HTTP status and
  /// Retry-After seconds, with the same meanings as the
  /// single-isolate path in relay_endpoint.dart
  /// (cooldown 429, upgrade rate 429, cap 429 + abuse
  /// cooldown). The caller broadcasts a +1 global delta
  /// on admission and a -1 on release.
  ({int status, int retryAfter})? admit(String ip) {
    final end = _cooldown[ip];
    if (end != null) {
      final remaining = end.difference(DateTime.now()).inSeconds;
      if (remaining > 0) return (status: 429, retryAfter: remaining + 1);
      _cooldown.remove(ip);
    }
    final bucket = _buckets.putIfAbsent(ip,
        () => TokenBucket(burst: upgradeBurst, perSecond: upgradesPerSecond));
    if (!bucket.allow() || !_globalUpgradeBucket.allow()) {
      return (status: 429, retryAfter: 1);
    }
    if (globalEstimate >= globalCap || countOf(ip) >= perIpCap) {
      abuse(ip);
      return (status: 429, retryAfter: 0);
    }
    _counts[ip] = countOf(ip) + 1;
    globalEstimate++;
    return null;
  }

  /// One admitted connection from [ip] ended.
  void release(String ip) {
    final left = countOf(ip) - 1;
    if (left <= 0) {
      _counts.remove(ip);
    } else {
      _counts[ip] = left;
    }
    if (globalEstimate > 0) globalEstimate--;
  }

  /// Marks [ip] abusive: it waits out the configured
  /// reconnect cooldown in its shard owner.
  void abuse(String ip) {
    if (reconnectWaitSeconds <= 0 || ip.isEmpty) return;
    _cooldown[ip] = DateTime.now().add(Duration(seconds: reconnectWaitSeconds));
    if (_cooldown.length > 4096) {
      final now = DateTime.now();
      _cooldown.removeWhere((_, end) => end.isBefore(now));
    }
    if (_buckets.length > 4096) {
      _buckets.removeWhere((key, _) => !_counts.containsKey(key));
    }
  }

  /// A global delta from another isolate.
  void applyDelta(int delta) {
    globalEstimate += delta;
    if (globalEstimate < 0) globalEstimate = 0;
  }
}

/// [config] as a plain map that can cross isolates, for
/// WS workers. Moderation seed lists are not carried:
/// the main isolate already seeded them into SQLite and
/// workers read the lists from there.
Map<String, Object?> configToMap(RelayConfig c) => {
      'name': c.name,
      'software': c.software,
      'version': c.version,
      'description': c.description,
      'iconUrl': c.iconUrl,
      'bannerUrl': c.bannerUrl,
      'contact': c.contact,
      'publicUrl': c.publicUrl,
      'admins': c.admins.toList(),
      'minPow': c.minPow,
      'wsWorkers': c.wsWorkers,
      'sqlReaderWorkers': c.sqlReaderWorkers,
      'verificationCacheMb': c.verificationCacheMb,
      'groupsCacheMb': c.groupsCacheMb,
      'countsCacheMb': c.countsCacheMb,
      'queriesCacheMb': c.queriesCacheMb,
      'cuckooCacheMb': c.cuckooCacheMb,
      'preparedCacheMb': c.preparedCacheMb,
      'outputQueueMb': c.outputQueueMb,
      'sqliteCacheMb': c.sqliteCacheMb,
      'maxMessage': c.maxMessage,
      'maxSubscriptions': c.maxSubscriptions,
      'maxFilters': c.maxFilters,
      'maxFilterValues': c.maxFilterValues,
      'maxLimit': c.maxLimit,
      'maxTags': c.maxTags,
      'maxAuthenticatedPerConnection': c.maxAuthenticatedPerConnection,
      'maxConnectionsPerIp': c.maxConnectionsPerIp,
      'maxConnections': c.maxConnections,
      'messageBurst': c.messageBurst,
      'messagesPerSecond': c.messagesPerSecond,
      'totalUpgradeBurst': c.totalUpgradeBurst,
      'totalUpgradesPerSecond': c.totalUpgradesPerSecond,
      'reconnectWaitSeconds': c.reconnectWaitSeconds,
      'experimentalNips': c.experimentalNips.toList(),
      'writeFrameMs': c.writeFrameMs,
      'writeBatchMax': c.writeBatchMax,
      'ftsFlushSeconds': c.ftsFlushSeconds,
      'ftsFlushMax': c.ftsFlushMax,
      'privateEvents': c.privateEvents,
      'devMode': c.devMode,
      'nativeSecp256k1': c.nativeSecp256k1,
      'nativeJson': c.nativeJson,
    };

/// Inverse of [configToMap].
RelayConfig configFromMap(Map<String, Object?> m) => RelayConfig(
      name: m['name'] as String,
      software: m['software'] as String,
      version: m['version'] as String,
      description: m['description'] as String,
      iconUrl: m['iconUrl'] as String?,
      bannerUrl: m['bannerUrl'] as String?,
      contact: m['contact'] as String?,
      publicUrl: m['publicUrl'] as String?,
      admins: (m['admins'] as List).cast<String>().toSet(),
      minPow: m['minPow'] as int,
      wsWorkers: m['wsWorkers'] as int,
      sqlReaderWorkers: m['sqlReaderWorkers'] as int,
      verificationCacheMb: m['verificationCacheMb'] as int,
      groupsCacheMb: m['groupsCacheMb'] as int,
      countsCacheMb: m['countsCacheMb'] as int,
      queriesCacheMb: m['queriesCacheMb'] as int,
      cuckooCacheMb: m['cuckooCacheMb'] as int,
      preparedCacheMb: m['preparedCacheMb'] as int,
      outputQueueMb: m['outputQueueMb'] as int,
      sqliteCacheMb: m['sqliteCacheMb'] as int,
      maxMessage: m['maxMessage'] as int,
      maxSubscriptions: m['maxSubscriptions'] as int,
      maxFilters: m['maxFilters'] as int,
      maxFilterValues: m['maxFilterValues'] as int,
      maxLimit: m['maxLimit'] as int,
      maxTags: m['maxTags'] as int,
      maxAuthenticatedPerConnection: m['maxAuthenticatedPerConnection'] as int,
      maxConnectionsPerIp: m['maxConnectionsPerIp'] as int,
      maxConnections: m['maxConnections'] as int,
      messageBurst: m['messageBurst'] as int,
      messagesPerSecond: m['messagesPerSecond'] as int,
      totalUpgradeBurst: m['totalUpgradeBurst'] as int,
      totalUpgradesPerSecond: m['totalUpgradesPerSecond'] as int,
      reconnectWaitSeconds: m['reconnectWaitSeconds'] as int,
      experimentalNips: (m['experimentalNips'] as List).cast<String>().toSet(),
      writeFrameMs: m['writeFrameMs'] as int,
      writeBatchMax: m['writeBatchMax'] as int,
      ftsFlushSeconds: m['ftsFlushSeconds'] as int,
      ftsFlushMax: m['ftsFlushMax'] as int,
      privateEvents: m['privateEvents'] as bool,
      devMode: m['devMode'] as bool,
      nativeSecp256k1: m['nativeSecp256k1'] as bool? ?? true,
      nativeJson: m['nativeJson'] as bool? ?? true,
    );
