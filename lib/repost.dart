/// NIP-18 Reposts, relay side: kind 6 reposts a kind 1 note and
/// kind 16 is the generic repost of any other kind. Both carry
/// an `e` tag with the reposted id (and a relay URL as third
/// element), a `p` tag with the original author and, in the
/// generic one, a `k` tag with the reposted kind and an `a` tag
/// with the coordinate when it is replaceable/addressable. The
/// `content` is the stringified JSON of the reposted event (it
/// may be empty in kind 6; in kind 16 of a replaceable event
/// without an `a` tag it is required, since otherwise there is
/// no way to know which version was reposted).
///
/// The relay validates the shape and, when there is embedded
/// JSON, that it is a real event (id and Schnorr signature
/// verify) matching the `e`/`p`/`k` tags: a repost cannot embed
/// an event other than the one it declares, nor can a kind 6
/// embed something that is not kind 1, nor a kind 16 embed a
/// kind 1 (that is what kind 6 is for). It also validates the
/// `q` quote-repost tags on any event: hex64 id or
/// `kind:pubkey:d` coordinate, ws(s) relay hint and hex64
/// pubkey. Valid reposts are stored, broadcast and filtered by
/// `#e`/`#p`/`#k`/`#a`/`#q`.
library;

import 'event.dart';
import 'limits.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);

bool _isRelayUrl(String s) => s.startsWith('ws://') || s.startsWith('wss://');

/// Null when the `q` tags are well formed, the reason
/// otherwise. Applies to any kind (quote repost), not
/// only to 6/16.
String? _badQReason(Event event) {
  // With no q tag there is nothing to validate: do not
  // scan the tags of every EVENT (see Event.tagNames).
  if (!event.hasTag('q')) return null;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'q') continue;
    if (t.length < 2 ||
        (!_hex64.hasMatch(t[1]) && !_coordinate.hasMatch(t[1]))) {
      return 'invalid: tag q debe ser id hex64 o coordenada '
          'kind:pubkey:d (NIP-18)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_isRelayUrl(t[2])) {
      return 'invalid: hint de relay del tag q no es ws(s):// (NIP-18)';
    }
    if (t.length >= 4 && t[3].isNotEmpty && !_hex64.hasMatch(t[3])) {
      return 'invalid: pubkey del tag q no es hex64 (NIP-18)';
    }
  }
  return null;
}

/// Why [event] is a malformed NIP-18 repost, or null when it
/// is well formed or not a repost at all. Any `q` quote-repost
/// tag must hold a hex64 id or a `kind:pubkey:d` coordinate,
/// with a ws(s) relay hint and a hex64 pubkey when present.
/// A kind 6 or 16 repost needs an `e` tag with the reposted
/// hex64 id (a relay URL in it must be ws(s)), hex64 `p` tags,
/// and consistent `k` tags: kind 6 only reposts kind 1 and
/// kind 16 never does. An `a` coordinate must agree with the
/// declared `k` and `p`. Empty `content` is fine except for a
/// kind 16 repost of a replaceable event without an `a` tag,
/// which must embed the full JSON; embedded JSON must be the
/// declared event itself, with a verifying id and signature.
String? invalidRepostReason(Event event) {
  final qReason = _badQReason(event);
  if (qReason != null) return qReason;
  if (event.kind != 6 && event.kind != 16) return null;

  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
      ];

  // e is required: the reposted id, hex64, with a relay URL
  // as third element (the spec says MUST; empty/absent is
  // accepted because real clients omit it, but when present
  // it must be a real ws(s) URL, not any text).
  final es = tags('e');
  if (es.isEmpty) {
    return 'invalid: repost kind ${event.kind} sin tag e (NIP-18)';
  }
  for (final t in es) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag e de repost no es id hex64 (NIP-18)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_isRelayUrl(t[2])) {
      return 'invalid: URL de relay del tag e no es ws(s):// (NIP-18)';
    }
  }
  final repostedId = es.first[1];

  final ps = tags('p');
  for (final t in ps) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag p de repost no es pubkey hex64 (NIP-18)';
    }
  }

  // k: the reposted kind. In kind 6, when present, it must
  // be 1; in kind 16 it says what is reposted and cannot
  // be 1.
  int? repostedKind;
  for (final t in tags('k')) {
    final k = t.length >= 2 ? int.tryParse(t[1]) : null;
    if (k == null || k < 0 || k > 65535) {
      return 'invalid: tag k de repost no es kind numérico (NIP-18)';
    }
    repostedKind ??= k;
    if (k != repostedKind) {
      return 'invalid: tags k de repost contradictorios (NIP-18)';
    }
  }
  if (event.kind == 6 && repostedKind != null && repostedKind != 1) {
    return 'invalid: repost kind 6 es solo para kind 1, '
        'k=$repostedKind va en kind 16 (NIP-18)';
  }
  if (event.kind == 16 && repostedKind == 1) {
    return 'invalid: repost genérico kind 16 no repostea kind 1, '
        'para eso está kind 6 (NIP-18)';
  }

  // a: coordinate of the reposted replaceable/addressable
  // event; when present, its kind/pubkey must match the
  // declared k/p.
  final as = tags('a');
  for (final t in as) {
    final m = t.length >= 2 ? _coordinate.firstMatch(t[1]) : null;
    if (m == null) {
      return 'invalid: tag a de repost no es coordenada '
          'kind:pubkey:d (NIP-18)';
    }
    final kindA = int.parse(m.group(1)!);
    if (repostedKind != null && kindA != repostedKind) {
      return 'invalid: tag a (kind $kindA) no coincide con '
          'k=$repostedKind (NIP-18)';
    }
    if (ps.isNotEmpty && m.group(2) != ps.first[1]) {
      return 'invalid: tag a no coincide con el autor del tag p '
          '(NIP-18)';
    }
  }

  // Content: empty is fine in kind 6 and in kind 16 with an
  // a tag. In kind 16 of a replaceable/addressable event
  // without a, the spec requires the full JSON of the
  // reposted version.
  final content = event.content.trim();
  final isReplaceable = repostedKind != null &&
      (repostedKind == 0 ||
          repostedKind == 3 ||
          (repostedKind >= 10000 && repostedKind < 40000));
  if (content.isEmpty) {
    if (event.kind == 16 && isReplaceable && as.isEmpty) {
      return 'invalid: repost kind 16 de reemplazable sin tag a '
          'debe embeber el JSON completo (NIP-18)';
    }
    return null;
  }

  // Embedded JSON: it must be the declared event, really
  // signed. If it does not verify or match, the repost is
  // fake.
  dynamic raw;
  try {
    raw = boundedJsonDecode(content);
  } catch (_) {
    return 'invalid: content de repost no es JSON del evento '
        'reposteado ni vacío (NIP-18)';
  }
  final embedded = Event.fromJson(raw);
  if (embedded == null) {
    return 'invalid: content de repost no es un evento válido '
        '(NIP-18)';
  }
  final embeddedReason = embedded.validate();
  if (embeddedReason != null) {
    return 'invalid: evento embebido en el repost no verifica: '
        '$embeddedReason (NIP-18)';
  }
  if (embedded.id != repostedId) {
    return 'invalid: evento embebido no es el del tag e (NIP-18)';
  }
  if (event.kind == 6 && embedded.kind != 1) {
    return 'invalid: repost kind 6 embebe kind ${embedded.kind}, '
        'solo kind 1 (NIP-18)';
  }
  if (event.kind == 16 && embedded.kind == 1) {
    return 'invalid: repost genérico kind 16 embebe kind 1, '
        'para eso está kind 6 (NIP-18)';
  }
  if (repostedKind != null && embedded.kind != repostedKind) {
    return 'invalid: evento embebido kind ${embedded.kind} no '
        'coincide con k=$repostedKind (NIP-18)';
  }
  if (ps.isNotEmpty && embedded.pubkey != ps.first[1]) {
    return 'invalid: evento embebido no es del autor del tag p '
        '(NIP-18)';
  }
  return null;
}
