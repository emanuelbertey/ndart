/// Periodic console statistics line: total stored events,
/// events added since the previous line and distinct IPs
/// currently connected. Console only; nothing here is
/// exposed over HTTP or in the NIP-11 document.
library;

import 'dart:async';
import 'dart:io';

/// Prints one statistics line every [interval] (30 minutes
/// by default), even with no clients connected. A failing
/// count skips that line instead of breaking the relay.
class ConsoleStats {
  /// Creates the reporter over two counters: [totalEvents]
  /// (events stored right now) and [distinctConnectedIps]
  /// (distinct IPs among live connections). Lines go to
  /// [log], standard output by default.
  ConsoleStats({
    required this.totalEvents,
    required this.distinctConnectedIps,
    this.interval = const Duration(minutes: 30),
    void Function(String line)? log,
  }) : _log = log ?? ((line) => stdout.writeln(line));

  /// Events stored right now.
  final int Function() totalEvents;

  /// Distinct IPs among live connections right now.
  final int Function() distinctConnectedIps;

  /// Time between lines. Zero or negative disables the
  /// reporter entirely.
  final Duration interval;

  final void Function(String line) _log;
  Timer? _timer;
  int? _lastTotal;

  /// Starts the timer. The baseline for "new events" is the
  /// total right now, so the first line (one [interval]
  /// later) counts what arrived since startup.
  void start() {
    stop();
    if (interval <= Duration.zero) return;
    _lastTotal = _safeTotal();
    _timer = Timer.periodic(interval, (_) => report());
  }

  /// Stops the timer; no further lines are printed.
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

  /// Prints one line now and returns it, or returns null
  /// (printing nothing) when a counter fails. Deletions can
  /// shrink the total; new events never go below zero.
  String? report() {
    try {
      final total = totalEvents();
      final last = _lastTotal;
      final added = last == null || total < last ? 0 : total - last;
      _lastTotal = total;
      final line = 'estadísticas: eventos $total '
          '(+$added nuevos), '
          'IP distintas conectadas: ${distinctConnectedIps()}';
      _log(line);
      return line;
    } catch (_) {
      return null;
    }
  }
}
