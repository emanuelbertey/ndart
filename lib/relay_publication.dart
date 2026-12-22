/// The relay's own NIP-65/66 self-publication, governed by
/// `[publication]` in relay.toml: with `auto_push = false`
/// (the default) it is OFF — no outbound connections, no
/// self-signed events sent anywhere. With
/// `auto_push = true`, the relay signs, with its own
/// identity, its kind 10002 relay list (its URL), its
/// kind 30166 self-monitoring record and its kind 10166
/// monitor announcement, and publishes them over WebSocket
/// as a client to the configured seed relays, at startup
/// and then every `interval_seconds`. Without its own URL
/// (`[server] url`) or without seeds it does not publish
/// and warns instead. The private key never leaves the
/// process and is never printed.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'relay_config.dart';
import 'event.dart';
import 'identity.dart';
import 'relay_list.dart';
import 'limits.dart';
import 'supported_nips.dart';

/// Publishes the relay's own NIP-65/66 events to seed
/// relays when `auto_push` is on; fully inert when off.
class RelayPublication {
  /// Creates the publisher for [config] signing with
  /// [identity] (null means no identity, so nothing can be
  /// published). [onWarn] receives warnings; by default
  /// they go to stderr prefixed with `warning: `.
  RelayPublication(this.config, this.identity, {void Function(String)? onWarn})
    : _onWarn = onWarn ?? ((m) => stderr.writeln('warning: $m'));

  /// Relay configuration; its `[publication]` settings
  /// govern whether and where anything is published.
  final RelayConfig config;

  /// The relay identity that signs the self-events, or
  /// null when the relay has none.
  final RelayIdentity? identity;
  final void Function(String) _onWarn;
  Timer? _timer;
  bool _publishing = false;

  /// True when `auto_push` is on and there is something to
  /// publish with (identity, own URL and seeds), i.e. the
  /// periodic timer is running.
  bool get active => _timer != null;

  /// Own URL normalized, or null when it is not configured
  /// or is not a valid ws(s) relay URL.
  String? get _ownUrl {
    final url = config.publicUrl;
    return url == null ? null : urlRelayNormalized(url);
  }

  /// Starts publication when `auto_push = true`: publishes
  /// once right away and then on every interval. When off
  /// it does nothing at all — no connections, no signing.
  /// When on but missing the identity, the own URL or the
  /// seeds, it warns once and stays off.
  void start() {
    if (!config.autoPush) return;
    if (identity == null) {
      _onWarn(
        '[publication] auto_push=true without relay identity; '
        'not publishing 65/66',
      );
      return;
    }
    if (_ownUrl == null) {
      _onWarn(
        '[publication] auto_push=true without [server] url; '
        'not publishing 65/66',
      );
      return;
    }
    if (config.publicationRelays.isEmpty) {
      _onWarn(
        '[publication] auto_push=true without seed relays; '
        'not publishing 65/66',
      );
      return;
    }
    _timer = Timer.periodic(
      Duration(seconds: config.publicationIntervalSeconds),
      (_) => unawaited(publishNow()),
    );
    unawaited(publishNow());
  }

  /// Stops the periodic publication timer, if running.
  /// A publish already in flight finishes on its own.
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// The relay's own kind 10002/30166/10166 events, signed
  /// with the relay identity. They are only built when
  /// `auto_push` is on and an own URL is configured;
  /// otherwise the list is empty and nothing is signed.
  List<Event> selfEvents() {
    final id = identity;
    final url = _ownUrl;
    if (!config.autoPush || id == null || url == null) return const [];
    final info11 = jsonEncode({
      'name': config.name,
      'description': config.description,
      'software': config.software,
      'version': config.version,
      'supported_nips': supportedNips,
      'supported_nip_extensions': [
        ...supportedNipExtensions,
        ...config.experimentalNips,
      ],
    });
    return [
      Event.create(
        id.keys,
        kind: 10002,
        content: '',
        tags: [
          ['r', url],
        ],
      ),
      Event.create(
        id.keys,
        kind: 30166,
        content: info11,
        tags: [
          ['d', url],
          ['n', 'clearnet'],
          for (final nip in supportedNips) ['N', '$nip'],
          ['R', '!payment'],
          ['R', '!auth'],
          ['R', config.minPow > 0 ? 'pow' : '!pow'],
        ],
      ),
      Event.create(
        id.keys,
        kind: 10166,
        content: '',
        tags: [
          ['frequency', '${config.publicationIntervalSeconds}'],
          ['timeout', 'open', '5000'],
          ['c', 'open'],
          ['c', 'read'],
          ['c', 'write'],
          ['c', 'nip11'],
        ],
      ),
    ];
  }

  /// Publishes the self-events to every seed relay, all
  /// seeds in parallel, and returns how many `OK` replies
  /// accepted them in total. With `auto_push` off — or
  /// while a previous publish is still running — it
  /// returns 0 without opening any connection.
  Future<int> publishNow() async {
    if (!config.autoPush || _publishing) return 0;
    final events = selfEvents();
    if (events.isEmpty || config.publicationRelays.isEmpty) return 0;
    _publishing = true;
    try {
      // All seeds at once: in series, one slow seed delayed
      // the rest by its whole timeout (measured with
      // an external bench: 4 seeds with OK at 2 s,
      // the last one received its EVENTs 6.11 s after the
      // first; in parallel the offset is just connecting).
      // The list comes from the operator (relay.toml) and
      // does not grow with clients, so the parallelism
      // needs no bound.
      final results = await Future.wait([
        for (final seed in config.publicationRelays) _publishTo(seed, events),
      ]);
      return results.fold<int>(0, (sum, n) => sum + n);
    } finally {
      _publishing = false;
    }
  }

  Future<int> _publishTo(String seed, List<Event> events) async {
    WebSocket? ws;
    var accepted = 0;
    try {
      ws = await WebSocket.connect(seed).timeout(const Duration(seconds: 10));
      final pending = {for (final e in events) e.id};
      final done = Completer<void>();
      final sub = ws.listen(
        (message) {
          // Only the small OK reply is expected: a giant frame
          // from the seed is never decoded (jsonDecode of a
          // tens-of-MB string on the main isolate), and a
          // binary frame cannot break the cast.
          if (message is! String || message.length > 65536) return;
          try {
            final m = boundedJsonDecode(message);
            if (m is List && m.length >= 3 && m[0] == 'OK') {
              if (pending.remove(m[1]) && m[2] == true) accepted++;
              if (pending.isEmpty && !done.isCompleted) {
                done.complete();
              }
            }
          } catch (_) {
            // A reply that is not our JSON is simply ignored.
          }
        },
        onError: (_) {
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );
      for (final e in events) {
        ws.add(jsonEncode(['EVENT', e.toJson()]));
      }
      await done.future.timeout(const Duration(seconds: 10), onTimeout: () {});
      await sub.cancel();
    } catch (e) {
      _onWarn(
        '[publication] could not publish 65/66 to '
        '$seed: $e',
      );
    } finally {
      try {
        await ws?.close();
      } catch (_) {
        // Seed cut the connection: nothing left to close.
      }
    }
    return accepted;
  }
}
