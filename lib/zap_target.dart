/// NIP-75 zap goals (fundraising), relay side: kind 9041 is
/// a regular event, its human-readable description lives in
/// `content`, and it is funded by zapping the event itself
/// (9735 receipts carrying an `#e` tag pointing at the goal,
/// which NIP-01/SQLite filtering already handles). Only the
/// shape is validated here.
///
/// Required by the spec: exactly one `amount` tag (the goal
/// in millisats, a positive integer) and exactly one
/// `relays` tag with at least one ws(s) URL, without
/// repeats — that is where the zaps are sent and counted, so
/// a goal without relays cannot be tallied. Known optional
/// tags, when present, must have their shape: `closed_at`
/// as a unix timestamp (later receipts do not count; the
/// client decides that when summing), `image` as an http(s)
/// URL, `summary` as text, `r` as a non-repeated http(s)
/// URL and `a` as the coordinate of an addressable event
/// (kind 30000-39999) with an optional ws(s) hint, without
/// repeats. Multiple beneficiaries go in NIP-57 `zap` tags,
/// which `zap.dart` validates wherever they appear.
///
/// The `goal` tag is also validated wherever it appears: an
/// addressable event links its goal with a `goal` tag
/// holding the goal's hex64 id and an optional ws(s) relay
/// hint, without repeating the same goal. Unknown tags
/// pass through.
library;

import 'event.dart';

/// The NIP-75 zap goal kind.
const kindZapTarget = 9041;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _integer = RegExp(r'^\d+$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);

bool _validUrl(String value, Set<String> schemes) {
  final uri = Uri.tryParse(value);
  return uri != null && schemes.contains(uri.scheme) && uri.host.isNotEmpty;
}

String _invalid(String detail) => 'invalid: $detail (NIP-75)';

List<List<String>> _tags(Event event, String name) => [
  for (final t in event.tags)
    if (t.isNotEmpty && t[0] == name) t,
];

/// The `goal` tag on any kind: null when it is well formed.
String? _goalReason(Event event) {
  final seen = <String>{};
  for (final tag in _tags(event, 'goal')) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length == 3 && !_validUrl(tag[2], {'ws', 'wss'}))) {
      return _invalid(
        'tag goal debe ser ["goal", <id hex64>, '
        '<relay hint ws(s) opcional>]',
      );
    }
    if (!seen.add(tag[1])) {
      return _invalid('tag goal repetido para el mismo objetivo');
    }
  }
  return null;
}

/// Null when the event is neither a zap goal nor carries a
/// `goal` tag, or when it is well formed; otherwise the
/// rejection reason.
String? invalidZapTargetReason(Event event) {
  if (event.kind != kindZapTarget && !event.hasTag('goal')) {
    return null;
  }
  final goalReason = _goalReason(event);
  if (goalReason != null) return goalReason;
  if (event.kind != kindZapTarget) return null;

  if (event.content.trim().isEmpty) {
    return _invalid('objetivo de zap sin descripción en content');
  }

  // amount: exactly one, positive integer millisats.
  final amounts = _tags(event, 'amount');
  if (amounts.length != 1 ||
      amounts.single.length != 2 ||
      !_integer.hasMatch(amounts.single[1]) ||
      amounts.single[1].length > 18 ||
      BigInt.parse(amounts.single[1]) <= BigInt.zero) {
    return _invalid(
      'objetivo de zap exige un solo tag amount '
      'en millisats enteros positivos',
    );
  }

  final relays = _tags(event, 'relays');
  if (relays.length != 1 || relays.single.length < 2) {
    return _invalid(
      'objetivo de zap exige un solo tag relays '
      'con al menos un relay donde contar los zaps',
    );
  }
  final urls = relays.single.sublist(1);
  if (urls.any((u) => !_validUrl(u, {'ws', 'wss'})) ||
      urls.toSet().length != urls.length) {
    return _invalid(
      'tag relays del objetivo con URLs ws(s) '
      'sin repetir',
    );
  }

  // Optional closed_at: unix timestamp in seconds.
  final closed = _tags(event, 'closed_at');
  if (closed.length > 1) {
    return _invalid('tag closed_at duplicado en objetivo de zap');
  }
  if (closed.isNotEmpty) {
    final tag = closed.single;
    final value = tag.length == 2 ? int.tryParse(tag[1]) : null;
    if (value == null || value <= 0 || tag[1] != '$value') {
      return _invalid(
        'closed_at del objetivo no es timestamp '
        'unix en segundos',
      );
    }
  }

  final images = _tags(event, 'image');
  if (images.length > 1 ||
      (images.isNotEmpty &&
          (images.single.length != 2 ||
              !_validUrl(images.single[1], {'http', 'https'})))) {
    return _invalid(
      'image del objetivo debe ser una sola URL '
      'http(s)',
    );
  }
  final summaries = _tags(event, 'summary');
  if (summaries.length > 1 ||
      (summaries.isNotEmpty &&
          (summaries.single.length != 2 ||
              summaries.single[1].trim().isEmpty))) {
    return _invalid(
      'summary del objetivo debe ser un solo '
      'texto no vacío',
    );
  }

  final references = <String>{};
  for (final tag in _tags(event, 'r')) {
    if (tag.length != 2 || !_validUrl(tag[1], {'http', 'https'})) {
      return _invalid(
        'tag r del objetivo debe ser una URL '
        'http(s)',
      );
    }
    if (!references.add('r:${tag[1]}')) {
      return _invalid('tag r repetido en objetivo de zap');
    }
  }
  for (final tag in _tags(event, 'a')) {
    final m = tag.length >= 2 ? _coordinate.firstMatch(tag[1]) : null;
    final kind = m == null ? null : int.tryParse(m.group(1)!);
    if (tag.length < 2 ||
        tag.length > 3 ||
        kind == null ||
        kind < 30000 ||
        kind > 39999 ||
        (tag.length == 3 && !_validUrl(tag[2], {'ws', 'wss'}))) {
      return _invalid(
        'tag a del objetivo debe ser coordenada '
        'de direccionable kind:pubkey:d (30000-39999) con '
        'hint ws(s) opcional',
      );
    }
    if (!references.add('a:${tag[1]}')) {
      return _invalid('tag a repetido en objetivo de zap');
    }
  }
  return null;
}
