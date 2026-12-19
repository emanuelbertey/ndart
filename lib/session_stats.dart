/// In-memory statistics of the current relay session:
/// IPs seen, event kinds and authors seen, and the
/// periodic 30-minute records. Session only: nothing here
/// is written to disk, and a restart starts from zero.
/// Console only; never exposed over HTTP or in NIP-11.
library;

/// One periodic statistics record (every 30 minutes by
/// default): total stored events, events added since the
/// previous record, distinct IPs connected and live
/// connections at that moment.
class StatsRecord {
  /// Creates a record; see the class docs for the fields.
  const StatsRecord({
    required this.at,
    required this.totalEvents,
    required this.addedEvents,
    required this.distinctIps,
    required this.connections,
  });

  /// When the record was taken.
  final DateTime at;

  /// Events stored in the database at that moment.
  final int totalEvents;

  /// Events added since the previous record (never
  /// negative; deletions can shrink the total).
  final int addedEvents;

  /// Distinct IPs among live connections then.
  final int distinctIps;

  /// Live connections then.
  final int connections;
}

/// What one IP did in this session.
class IpSeen {
  /// Connections opened from this IP in the session.
  int connections = 0;

  /// First connection of the session from this IP.
  DateTime? firstSeen;

  /// Most recent connection from this IP.
  DateTime? lastSeen;
}

/// Session counters and records, all in memory.
class SessionStats {
  /// When this session (relay start) began.
  final DateTime startedAt = DateTime.now();

  /// Periodic records, oldest first. Capped: the oldest
  /// drop off, so a relay up for months does not grow
  /// without bound (96 records = 48 hours at 30 minutes).
  final List<StatsRecord> records = [];
  static const _maxRecords = 96;

  /// IPs seen this session, by address.
  final Map<String, IpSeen> ips = {};

  /// Verified events received this session, by kind.
  final Map<int, int> kindCounts = {};

  /// Verified events received this session, by author
  /// pubkey (hex). Capped at [_maxPubkeys] distinct
  /// authors; beyond that new authors are not tracked
  /// (the ones already tracked keep counting).
  final Map<String, int> pubkeyCounts = {};
  static const _maxPubkeys = 100000;

  /// Verified events received this session, all kinds.
  int eventsSeen = 0;

  int? _lastRecordTotal;

  /// Notes a new connection from [ip].
  void noteConnect(String ip) {
    final seen = ips.putIfAbsent(ip, IpSeen.new);
    final now = DateTime.now();
    seen.connections++;
    seen.firstSeen ??= now;
    seen.lastSeen = now;
  }

  /// Notes one verified event received this session.
  void noteEvent(String pubkey, int kind) {
    eventsSeen++;
    kindCounts[kind] = (kindCounts[kind] ?? 0) + 1;
    final current = pubkeyCounts[pubkey];
    if (current != null) {
      pubkeyCounts[pubkey] = current + 1;
    } else if (pubkeyCounts.length < _maxPubkeys) {
      pubkeyCounts[pubkey] = 1;
    }
  }

  /// Takes one periodic record now and returns it. The
  /// first record counts added events from [baselineTotal]
  /// (the total at startup) when given.
  StatsRecord record({
    required int totalEvents,
    required int distinctIps,
    required int connections,
    int? baselineTotal,
  }) {
    final last = _lastRecordTotal ?? baselineTotal;
    final added = last == null || totalEvents < last ? 0 : totalEvents - last;
    _lastRecordTotal = totalEvents;
    final entry = StatsRecord(
      at: DateTime.now(),
      totalEvents: totalEvents,
      addedEvents: added,
      distinctIps: distinctIps,
      connections: connections,
    );
    records.add(entry);
    if (records.length > _maxRecords) records.removeAt(0);
    return entry;
  }

  /// The [n] most active authors this session, most events
  /// first (ties by pubkey, so the order is stable).
  List<(String, int)> topPubkeys(int n) {
    final entries = pubkeyCounts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return [for (final e in entries.take(n)) (e.key, e.value)];
  }

  /// Kinds seen this session, most events first.
  List<(int, int)> topKinds() {
    final entries = kindCounts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return [for (final e in entries) (e.key, e.value)];
  }
}

/// The NIP a kind belongs to, for the common kinds; null
/// when there is no single well-known NIP for it.
String? nipForKind(int kind) => switch (kind) {
      0 || 1 || 2 => 'NIP-01',
      3 => 'NIP-02',
      4 => 'NIP-04',
      5 => 'NIP-09',
      6 || 16 => 'NIP-18',
      7 => 'NIP-25',
      8 || 30009 => 'NIP-58',
      9 || 10 || 11 || 12 => 'NIP-29',
      13 => 'NIP-59',
      14 || 15 => 'NIP-17',
      20 || 21 || 22 => 'NIP-71',
      40 || 41 || 42 || 43 || 44 => 'NIP-28',
      62 => 'NIP-62',
      64 => 'NIP-64',
      1059 => 'NIP-59',
      1063 => 'NIP-94',
      1111 => 'NIP-22',
      1984 => 'NIP-56',
      9734 || 9735 => 'NIP-57',
      10000 => 'NIP-51',
      10002 => 'NIP-65',
      10050 => 'NIP-17',
      22242 => 'NIP-42',
      24242 => 'NIP-98',
      27235 => 'NIP-98',
      30000 || 30001 || 30003 => 'NIP-51',
      30023 => 'NIP-23',
      30078 => 'NIP-78',
      30311 => 'NIP-53',
      31922 || 31923 => 'NIP-52',
      31989 || 31990 => 'NIP-89',
      34550 => 'NIP-72',
      _ => null,
    };
