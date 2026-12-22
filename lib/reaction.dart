/// NIP-25 reactions, relay side: kind 7 reacts to a Nostr
/// event (an `e` tag is required by the spec and the last
/// one is the target; `p` is the author, `a` the
/// coordinate when the
/// target is addressable, and `k` the reacted-to kind),
/// while kind 17 reacts to external content (`k` type and
/// `i` id tags, NIP-73). The content `+` or empty means a
/// like, `-` a dislike, and an emoji or `:shortcode:` with
/// its `emoji` tag (NIP-30) a custom reaction. The relay
/// validates the shape and stores, relays, and filters by
/// `#e`/`#p`/`#a`/`#k`/`#i`.
library;

import 'event.dart';
import 'hex.dart';

/// Whether [value] is a non-empty shortcode name
/// (`[A-Za-z0-9_-]+`, the RegExp this replaces).
bool _isShortcodeName(String value) {
  if (value.isEmpty) return false;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final ok =
        (c >= 0x30 && c <= 0x39) || // 0-9
        (c >= 0x41 && c <= 0x5a) || // A-Z
        (c >= 0x61 && c <= 0x7a) || // a-z
        c == 0x5f || // _
        c == 0x2d; // -
    if (!ok) return false;
  }
  return true;
}

/// The shortcode of a `:name:` content, or null when the
/// content is not exactly that (the anchored RegExp this
/// replaces; the name charset excludes `:`, so the first
/// and last characters decide).
String? _shortcodeOf(String content) {
  if (content.length < 3 ||
      content.codeUnitAt(0) != 0x3a ||
      content.codeUnitAt(content.length - 1) != 0x3a) {
    return null;
  }
  final name = content.substring(1, content.length - 1);
  return _isShortcodeName(name) ? name : null;
}

/// Whether [value] is a `kind:pubkey:d` coordinate
/// (`^(\d+):([0-9a-f]{64}):(.*)$` with dotAll, the RegExp
/// this replaces: ASCII digits, lowercase hex64, then a
/// `d` that may be empty and hold anything).
bool _isCoordinate(String value) {
  var i = 0;
  while (i < value.length) {
    final c = value.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) break;
    i++;
  }
  // digits, ':', hex64, ':' must all fit.
  if (i == 0 || i + 66 > value.length) return false;
  if (value.codeUnitAt(i) != 0x3a) return false;
  for (var j = i + 1; j < i + 65; j++) {
    final c = value.codeUnitAt(j);
    if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
      return false;
    }
  }
  return value.codeUnitAt(i + 65) == 0x3a;
}

/// Whether a kind 7 `k` tag value is a non-negative
/// numeric kind: `int.tryParse(value) != null` and not
/// starting with `-`, as before. The common all-digits
/// value (at most 10 digits, so it cannot overflow) is
/// decided by scanning; anything else (`+1`, `0x10`,
/// surrounding spaces, a huge number) falls back to
/// `int.tryParse`, so the accepted set is unchanged.
bool _isNumericKind(String value) {
  if (value.isNotEmpty && value.length <= 10) {
    var digits = true;
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) {
        digits = false;
        break;
      }
    }
    if (digits) return true;
  }
  return int.tryParse(value) != null && !value.startsWith('-');
}

/// Returns `null` when [event] is not a reaction or is
/// well formed, and the rejection reason otherwise.
///
/// Kind 7 needs at least one `e` tag holding a hex64 event
/// id (plus a hex64 pubkey hint when present) — or, as a
/// deliberate leniency of this relay, a non-empty `t`
/// hashtag tag instead: NIP-25 says there MUST always be
/// an `e` tag and `t` does not substitute it officially,
/// but some clients and datasets react to a topic with
/// only `t`, and accepting those breaks nothing (the
/// event is stored and indexed by its `t` like any
/// other). With neither `e` nor `t` the reaction is
/// rejected as before, and a malformed `e` is still
/// rejected even next to a good `t`. Any `p` tag
/// must hold a hex64 pubkey, any `a` tag a
/// `kind:pubkey:d` coordinate, and any `k` tag a
/// non-negative numeric kind. Kind 17 instead needs
/// non-empty `k` (external type) and `i` (external id)
/// tags. On either kind, a `:shortcode:` content needs
/// exactly one matching `emoji` tag with an http(s) URL,
/// and every `emoji` tag must be well formed.
///
/// One pass over the tags collects every category's first
/// failure and the reasons are then reported in the same
/// precedence as before (emoji, shortcode, then kind 17's
/// k/i or kind 7's e/p/a/k). This used to filter the tag
/// list once per category and check hex64, the coordinate
/// and the shortcode with RegExps: a typical kind 7
/// (e+p+k, `+`) cost ~3.79 us and one with a coordinate
/// and a custom emoji ~8.45 us, against ~0.31 and ~0.67
/// us for this scan, AOT, alternating rounds
/// (external bench, which also sweeps
/// 1,156 old-vs-new cases). Reactions are among the most
/// common events a relay receives.
String? invalidReactionReason(Event event) {
  if (event.kind != 7 && event.kind != 17) return null;

  var emojiCount = 0;
  String? emojiName;
  var emojiBad = false;
  var hasE = false;
  var hasT = false;
  String? eReason;
  var pBad = false;
  var aBad = false;
  var kBad = false;
  var hasK = false;
  var k17Bad = false;
  var hasI = false;
  var iBad = false;

  for (final t in event.tags) {
    if (t.isEmpty) continue;
    switch (t[0]) {
      case 'emoji':
        emojiCount++;
        if (emojiCount == 1 && t.length >= 2) emojiName = t[1];
        if (t.length < 3 ||
            !_isShortcodeName(t[1]) ||
            !(t[2].startsWith('https://') || t[2].startsWith('http://'))) {
          emojiBad = true;
        }
      case 'e':
        hasE = true;
        if (eReason == null) {
          if (t.length < 2 || !isLowercaseHex(t[1], 64)) {
            eReason =
                'invalid: tag e de reacción no es id '
                'hex64 (NIP-25)';
          } else if (t.length >= 4 &&
              t[3].isNotEmpty &&
              !isLowercaseHex(t[3], 64)) {
            eReason =
                'invalid: pubkey hint del tag e no es '
                'hex64 (NIP-25)';
          }
        }
      case 't':
        if (t.length >= 2 && t[1].isNotEmpty) hasT = true;
      case 'p':
        if (t.length < 2 || !isLowercaseHex(t[1], 64)) pBad = true;
      case 'a':
        if (t.length < 2 || !_isCoordinate(t[1])) aBad = true;
      case 'k':
        hasK = true;
        if (t.length < 2 || t[1].isEmpty) {
          k17Bad = true;
          kBad = true;
        } else if (!_isNumericKind(t[1])) {
          kBad = true;
        }
      case 'i':
        hasI = true;
        if (t.length < 2 || t[1].isEmpty) iBad = true;
    }
  }

  // Custom emoji: :shortcode: content requires exactly one
  // emoji tag with that shortcode and an http(s) URL; a
  // stray emoji tag must be well formed too.
  if (emojiBad) {
    return 'invalid: tag emoji debe ser '
        '["emoji", <shortcode>, <url http(s)>] (NIP-25/30)';
  }
  final short = _shortcodeOf(event.content);
  if (short != null && (emojiCount != 1 || emojiName != short)) {
    return 'invalid: reacción :$short: sin su único '
        'tag emoji (NIP-25/30)';
  }

  if (event.kind == 17) {
    // External content: k is the type (web, podcast:guid,
    // ...), i the external identifier; both are required
    // and non-empty.
    if (!hasK || k17Bad) {
      return 'invalid: reacción externa sin tag k de tipo '
          '(NIP-25)';
    }
    if (!hasI || iBad) {
      return 'invalid: reacción externa sin tag i (NIP-25/73)';
    }
    return null;
  }

  // Kind 7: e is required by the spec (a MUST) and hex64,
  // with the t-only leniency documented above; a pubkey
  // hint (fourth element), when present, is hex64 too.
  if (!hasE && !hasT) {
    return 'invalid: reacción kind 7 sin tag e ni t (NIP-25)';
  }
  if (eReason != null) return eReason;
  if (pBad) {
    return 'invalid: tag p de reacción no es pubkey hex64 '
        '(NIP-25)';
  }
  if (aBad) {
    return 'invalid: tag a de reacción no es coordenada '
        'kind:pubkey:d (NIP-25)';
  }
  if (kBad) {
    return 'invalid: tag k de reacción no es kind numérico '
        '(NIP-25)';
  }
  return null;
}
