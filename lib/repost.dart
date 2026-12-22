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
import 'hex.dart';
import 'limits.dart';

bool _isRelayUrl(String s) => s.startsWith('ws://') || s.startsWith('wss://');

/// The digit count of a `kind:pubkey:d` coordinate
/// (`^(\d+):([0-9a-f]{64}):(.*)$` with dotAll, the RegExp
/// this replaces: ASCII digits, lowercase hex64, then a
/// `d` that may be empty and hold anything), or -1 when
/// [value] is not one. The pubkey starts at the returned
/// count + 1.
int _coordinateDigits(String value) {
  var i = 0;
  while (i < value.length) {
    final c = value.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) break;
    i++;
  }
  // digits, ':', hex64, ':' must all fit.
  if (i == 0 || i + 66 > value.length) return -1;
  if (value.codeUnitAt(i) != 0x3a) return -1;
  for (var j = i + 1; j < i + 65; j++) {
    final c = value.codeUnitAt(j);
    if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
      return -1;
    }
  }
  return value.codeUnitAt(i + 65) == 0x3a ? i : -1;
}

/// The `k` tag value as a kind, or null when it is not
/// one: `int.tryParse` plus the 0..65535 range, as
/// before. The common all-digits value (at most 5
/// digits, so it cannot overflow) is decided by
/// scanning; anything else (`+1`, `0x10`, surrounding
/// spaces, a huge number) falls back to `int.tryParse`,
/// so the accepted set is unchanged.
int? _kindValue(String value) {
  if (value.isNotEmpty && value.length <= 5) {
    var result = 0;
    var digits = true;
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) {
        digits = false;
        break;
      }
      result = result * 10 + (c - 0x30);
    }
    if (digits) return result <= 65535 ? result : null;
  }
  final parsed = int.tryParse(value);
  return parsed != null && parsed >= 0 && parsed <= 65535 ? parsed : null;
}

/// Why a `q` tag is malformed, or null when it is well
/// formed: hex64 id or `kind:pubkey:d` coordinate, ws(s)
/// relay hint and hex64 pubkey when present.
String? _badQTag(List<String> t) {
  if (t.length < 2 ||
      (!isLowercaseHex(t[1], 64) && _coordinateDigits(t[1]) < 0)) {
    return 'invalid: tag q debe ser id hex64 o coordenada '
        'kind:pubkey:d (NIP-18)';
  }
  if (t.length >= 3 && t[2].isNotEmpty && !_isRelayUrl(t[2])) {
    return 'invalid: hint de relay del tag q no es ws(s):// (NIP-18)';
  }
  if (t.length >= 4 && t[3].isNotEmpty && !isLowercaseHex(t[3], 64)) {
    return 'invalid: pubkey del tag q no es hex64 (NIP-18)';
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
  final isRepost = event.kind == 6 || event.kind == 16;
  // With no q tag on a non-repost there is nothing to
  // validate: do not scan the tags of every EVENT (see
  // Event.tagNames).
  if (!isRepost && !event.hasTag('q')) return null;

  // One pass over the tags collects every category's first
  // failure and the reasons are then reported in the same
  // precedence as before (q, e, p, k, kind-vs-k, a). This
  // used to filter the tag list once per category and check
  // hex64 and the coordinate with RegExps: a typical kind 6
  // (e+p+k, empty content) cost ~3.66 us and a kind 16 with
  // a coordinate ~5.87 us, against ~0.38 and ~0.66 us for
  // the scan below (a quote q on a note ~3.1 -> ~0.32 us), AOT,
  // alternating rounds (external bench, which
  // also sweeps old-vs-new cases). A q failure returns at
  // once: q outranks every other category, and the first
  // failing q in tag order is the one reported. The `a`
  // coordinates are kept (value plus digit count) and only
  // judged after the pass, because they must agree with
  // the declared k/p wherever those tags sit.
  var hasE = false;
  String? repostedId;
  String? eReason;
  var hasP = false;
  String? firstP;
  var pBad = false;
  int? repostedKind;
  String? kReason;
  List<(String, int)>? aTags;

  for (final t in event.tags) {
    if (t.isEmpty) continue;
    switch (t[0]) {
      case 'q':
        final qReason = _badQTag(t);
        if (qReason != null) return qReason;
      case 'e' when isRepost:
        if (!hasE && t.length >= 2) repostedId = t[1];
        hasE = true;
        if (eReason == null) {
          if (t.length < 2 || !isLowercaseHex(t[1], 64)) {
            eReason = 'invalid: tag e de repost no es id hex64 (NIP-18)';
          } else if (t.length >= 3 && t[2].isNotEmpty && !_isRelayUrl(t[2])) {
            eReason = 'invalid: URL de relay del tag e no es ws(s):// (NIP-18)';
          }
        }
      case 'p' when isRepost:
        if (!hasP && t.length >= 2) firstP = t[1];
        hasP = true;
        if (t.length < 2 || !isLowercaseHex(t[1], 64)) pBad = true;
      case 'k' when isRepost:
        if (kReason == null) {
          final k = t.length >= 2 ? _kindValue(t[1]) : null;
          if (k == null) {
            kReason = 'invalid: tag k de repost no es kind numérico (NIP-18)';
          } else if (repostedKind == null) {
            repostedKind = k;
          } else if (k != repostedKind) {
            kReason = 'invalid: tags k de repost contradictorios (NIP-18)';
          }
        }
      case 'a' when isRepost:
        (aTags ??= []).add(
          t.length >= 2 ? (t[1], _coordinateDigits(t[1])) : ('', -1),
        );
    }
  }
  if (!isRepost) return null;

  // e is required: the reposted id, hex64, with a relay URL
  // as third element (the spec says MUST; empty/absent is
  // accepted because real clients omit it, but when present
  // it must be a real ws(s) URL, not any text).
  if (!hasE) {
    return 'invalid: repost kind ${event.kind} sin tag e (NIP-18)';
  }
  if (eReason != null) return eReason;
  if (pBad) {
    return 'invalid: tag p de repost no es pubkey hex64 (NIP-18)';
  }
  // k: the reposted kind. In kind 6, when present, it must
  // be 1; in kind 16 it says what is reposted and cannot
  // be 1.
  if (kReason != null) return kReason;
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
  if (aTags != null) {
    for (final (value, digits) in aTags) {
      if (digits < 0) {
        return 'invalid: tag a de repost no es coordenada '
            'kind:pubkey:d (NIP-18)';
      }
      final kindA = int.parse(value.substring(0, digits));
      if (repostedKind != null && kindA != repostedKind) {
        return 'invalid: tag a (kind $kindA) no coincide con '
            'k=$repostedKind (NIP-18)';
      }
      if (hasP && value.substring(digits + 1, digits + 65) != firstP) {
        return 'invalid: tag a no coincide con el autor del tag p '
            '(NIP-18)';
      }
    }
  }

  // Content: empty is fine in kind 6 and in kind 16 with an
  // a tag. In kind 16 of a replaceable/addressable event
  // without a, the spec requires the full JSON of the
  // reposted version.
  final content = event.content.trim();
  final isReplaceable =
      repostedKind != null &&
      (repostedKind == 0 ||
          repostedKind == 3 ||
          (repostedKind >= 10000 && repostedKind < 40000));
  if (content.isEmpty) {
    if (event.kind == 16 && isReplaceable && aTags == null) {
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
  if (hasP && embedded.pubkey != firstP) {
    return 'invalid: evento embebido no es del autor del tag p '
        '(NIP-18)';
  }
  return null;
}
