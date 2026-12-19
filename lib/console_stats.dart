/// Periodic session statistics recorder: every interval
/// (30 minutes by default) it records total stored events,
/// events added since the previous record and distinct
/// IPs connected into the in-memory [SessionStats].
/// Nothing is printed and nothing is written to disk:
/// the operator reads the records with the console
/// `stats` command (see console.dart). Console only;
/// never exposed over HTTP or in NIP-11.
library;

import 'dart:async';

import 'session_stats.dart';

/// Records one [StatsRecord] every [interval] into
/// [stats], even with no clients connected. A failing
/// counter skips that record instead of breaking the
/// relay.
class ConsoleStats {
  /// Creates the recorder over [stats] and three counters:
  /// [totalEvents] (events stored right now),
  /// [distinctConnectedIps] and [connections] (live
  /// connections right now).
  ConsoleStats({
    required this.stats,
    required this.totalEvents,
    required this.distinctConnectedIps,
    required this.connections,
    this.interval = const Duration(minutes: 30),
  });

  /// The in-memory session statistics records go into.
  final SessionStats stats;

  /// Events stored right now.
  final int Function() totalEvents;

  /// Distinct IPs among live connections right now.
  final int Function() distinctConnectedIps;

  /// Live connections right now.
  final int Function() connections;

  /// Time between records. Zero or negative disables the
  /// recorder entirely.
  final Duration interval;

  Timer? _timer;
  int? _baselineTotal;

  /// Starts the timer. The baseline for "added events" is
  /// the total right now, so the first record (one
  /// [interval] later) counts what arrived since startup.
  void start() {
    stop();
    if (interval <= Duration.zero) return;
    _baselineTotal = _safeTotal();
    _timer = Timer.periodic(interval, (_) => report());
  }

  /// Stops the timer; no further records are taken.
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  int? _safeTotal() {
    try {
      return totalEvents();
    } catch (_) {
      return null;
    }
  }

  /// Records one entry now and returns it, or returns null
  /// (recording nothing) when a counter fails. Deletions
  /// can shrink the total; added events never go below
  /// zero. Prints nothing.
  StatsRecord? report() {
    try {
      return stats.record(
        totalEvents: totalEvents(),
        distinctIps: distinctConnectedIps(),
        connections: connections(),
        baselineTotal: _baselineTotal,
      );
    } catch (_) {
      return null;
    }
  }
}
