/// NIP-40 expiration: the `expiration` tag carries a Unix
/// timestamp in seconds after which the event stops being
/// valid. This file only parses the tag and decides whether
/// the event has expired; rejecting it on publish and purging
/// it from storage are the handler's and the store's jobs.
library;

import 'event.dart';

/// The parsed NIP-40 expiration of an event: either a
/// [timestamp], an [error] for a malformed tag, or neither
/// when the event never expires.
class Expiration {
  /// Creates an expiration result directly; normally built
  /// with [Expiration.fromEvent] from a received event.
  const Expiration(this.timestamp, this.error);

  ///  /// Expiration time in Unix seconds; null when the event
  /// does not expire (or when [error] is set).
  final int? timestamp;

  ///  /// Why an `expiration` tag is malformed (missing, not a
  /// number, or negative); null when every tag parsed fine.
  /// The relay rejects such events instead of storing them.
  final String? error;

  ///  /// Parses the `expiration` tags of [e]. With several tags
  /// the earliest one wins, being the most restrictive; a
  /// single malformed tag makes the whole result an [error].
  factory Expiration.fromEvent(Event e) {
    if (!e.hasTag('expiration')) return const Expiration(null, null);
    int? earliest;
    for (final t in e.tags) {
      if (t.isEmpty || t[0] != 'expiration') continue;
      final value = t.length >= 2 ? int.tryParse(t[1]) : null;
      if (value == null || value < 0) {
        return const Expiration(
          null,
          'invalid: tag expiration mal formado (NIP-40)',
        );
      }
      if (earliest == null || value < earliest) earliest = value;
    }
    return Expiration(earliest, null);
  }

  ///  /// Whether the event has expired at [nowSeconds] (Unix
  /// seconds). Like rust-nostr, it expires once the timestamp
  /// is strictly before now: at the exact expiration second
  /// the event is still alive.
  bool expiredAt(int nowSeconds) =>
      timestamp != null && timestamp! < nowSeconds;

  /// Whether the event has already expired at the current
  /// time; see [expiredAt] for the exact-second rule.
  bool get expired => expiredAt(DateTime.now().millisecondsSinceEpoch ~/ 1000);
}
