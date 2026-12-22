/// NIP-66 relay monitoring, relay side: kind 30166
/// addressable discovery (the `d` tag is the normalized
/// URL of the monitored relay, or a hex64 pubkey when it
/// is not reachable by URL; rtt-open/read/write in ms,
/// `n` network, `T` type, `N` supported NIPs, `R`
/// requirements with `!` for false ones, `t` topic, `k`
/// accepted/rejected kinds, `g` geohash; content empty or
/// the relay's NIP-11 JSON) and the kind 10166 replaceable
/// monitor announcement (frequency in seconds, timeout per
/// check, `c` lowercase checks, `g` geohash).
/// The relay stores and serves these; trusting a monitor
/// is up to the client. Publishing its own is governed by
/// the `auto_push` setting under `[publication]` in
/// relay.toml.
library;

import 'event.dart';
import 'relay_list.dart';
import 'limits.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _pascal = RegExp(r'^[A-Z][A-Za-z0-9]*$');
final _lowercase = RegExp(r'^[a-z][a-z0-9-]*$');
const _networks = {'clearnet', 'tor', 'i2p', 'loki'};
const _requirements = {'auth', 'writes', 'pow', 'payment'};
const _rtt = {'rtt-open', 'rtt-read', 'rtt-write'};

bool _intIn(String value, int min, int max) {
  final n = int.tryParse(value);
  return n != null && n >= min && n <= max && '$n' == value;
}

/// Returns null when [event] is neither 30166 nor 10166,
/// or when it is well formed; otherwise returns the
/// rejection reason. For 30166 it checks the single `d`
/// tag (ws/wss relay URL or hex64 pubkey), the unique
/// rtt/n tags, the repeatable T/N/R/t/k/g/l tags and that
/// non-empty content is NIP-11 JSON. For 10166 it checks
/// the empty content, the single `frequency` tag, the
/// timeout tags and the lowercase `c` checks and `g`
/// geohashes, with no repeats.
String? invalidRelayMonitoringReason(Event event) {
  if (event.kind == 30166) return _reason30166(event);
  if (event.kind == 10166) return _reason10166(event);
  return null;
}

String? _reason30166(Event event) {
  final content = event.content.trim();
  if (content.isNotEmpty) {
    try {
      if (boundedJsonDecode(content) is! Map) {
        return 'invalid: content 30166 debe ser JSON NIP-11 (NIP-66)';
      }
    } catch (_) {
      return 'invalid: content 30166 debe ser JSON NIP-11 (NIP-66)';
    }
  }
  var d = 0;
  final unique = <String>{};
  final repeatable = <String>{};
  for (final t in event.tags) {
    if (t.isEmpty) continue;
    final name = t[0];
    if (name == 'd') {
      d++;
      if (t.length != 2 ||
          (urlRelayNormalized(t[1]) == null && !_hex64.hasMatch(t[1]))) {
        return 'invalid: tag d debe ser URL de relay ws(s) o '
            'pubkey hex64 (NIP-66)';
      }
      continue;
    }
    if (_rtt.contains(name) || name == 'n') {
      if (!unique.add(name) || t.length != 2) {
        return 'invalid: tag $name único con un valor (NIP-66)';
      }
      if (_rtt.contains(name) && !_intIn(t[1], 0, 600000)) {
        return 'invalid: tag $name debe ser ms enteros >= 0 (NIP-66)';
      }
      if (name == 'n' && !_networks.contains(t[1])) {
        return 'invalid: tag n debe ser clearnet/tor/i2p/loki (NIP-66)';
      }
      continue;
    }
    if (const {'T', 'N', 'R', 't', 'k', 'g', 'l'}.contains(name)) {
      if (t.length < 2 || t[1].isEmpty) {
        return 'invalid: tag $name sin valor (NIP-66)';
      }
      final key = '$name\u0000${t.sublist(1).join('\u0000')}';
      if (!repeatable.add(key)) {
        return 'invalid: tag $name repetido (NIP-66)';
      }
      final v = t[1];
      final bad = switch (name) {
        'T' => t.length != 2 || !_pascal.hasMatch(v),
        'N' => t.length != 2 || !_intIn(v, 0, 99999),
        'R' =>
          t.length != 2 ||
              !_requirements.contains(v.startsWith('!') ? v.substring(1) : v),
        'k' =>
          t.length != 2 ||
              !_intIn(v.startsWith('!') ? v.substring(1) : v, 0, 65535),
        'g' => t.length != 2 || !_geohash.hasMatch(v),
        't' => t.length != 2 || v.contains(RegExp(r'\s')),
        _ => false, // l: language + optional namespace
      };
      if (bad) return 'invalid: tag $name mal formado (NIP-66)';
    }
  }
  if (d != 1) {
    return 'invalid: descubrimiento 30166 exige un solo tag d (NIP-66)';
  }
  return null;
}

String? _reason10166(Event event) {
  if (event.content.isNotEmpty) {
    return 'invalid: content de anuncio de monitor debe ir vacío (NIP-66)';
  }
  var frequency = 0;
  final repeatable = <String>{};
  for (final t in event.tags) {
    if (t.isEmpty) continue;
    switch (t[0]) {
      case 'frequency':
        frequency++;
        if (t.length != 2 || !_intIn(t[1], 1, 31536000)) {
          return 'invalid: frequency debe ser segundos > 0 (NIP-66)';
        }
      case 'timeout':
        // ["timeout", check, ms], or ["timeout", ms] for all.
        final ms = t.length == 3 ? t[2] : (t.length == 2 ? t[1] : '');
        if ((t.length == 3 && !_lowercase.hasMatch(t[1])) ||
            !_intIn(ms, 1, 600000)) {
          return 'invalid: timeout debe ser [timeout, chequeo?, ms] '
              '(NIP-66)';
        }
      case 'c':
        if (t.length != 2 || !_lowercase.hasMatch(t[1])) {
          return 'invalid: chequeo c debe ir en minúscula (NIP-66)';
        }
        if (!repeatable.add('c\u0000${t[1]}')) {
          return 'invalid: chequeo c repetido (NIP-66)';
        }
      case 'g':
        if (t.length != 2 || !_geohash.hasMatch(t[1])) {
          return 'invalid: geohash g mal formado (NIP-66)';
        }
        if (!repeatable.add('g\u0000${t[1]}')) {
          return 'invalid: geohash g repetido (NIP-66)';
        }
    }
  }
  if (frequency != 1) {
    return 'invalid: anuncio 10166 exige un tag frequency (NIP-66)';
  }
  return null;
}
