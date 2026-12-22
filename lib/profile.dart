/// NIP-24, relay side: extra kind 0 metadata fields and the
/// generic `t`/`r` tags.
///
/// Kind 0: the content is the stringified JSON profile
/// (NIP-01); here it must be a JSON object and the known
/// fields must have the type the spec requires:
/// `display_name`/`website`/`banner`/`bot`/`birthday` from
/// NIP-24 plus the base `name`/`about`/`picture`/`nip05`/
/// `lud16`/`lud06`. Non-empty `website`/`banner`/`picture`
/// must be http(s) URLs, `bot` must be a boolean and
/// `birthday` an object with optional `year`, `month` and
/// `day` integer fields in range, forming a real date when
/// all three are present. The deprecated `displayName`/
/// `username` fields are accepted when they are strings:
/// the spec says clients ignore/remove them, and the relay
/// cannot rewrite a signed event. Unknown fields pass
/// through: other NIPs add their own and rejecting them
/// would break valid profiles.
///
/// Generic tags (when another NIP does not give them a
/// different meaning): `t` is a hashtag (no spaces, not
/// empty) in any kind. NIP-24 says the value MUST be
/// lowercase, but that binds the publishing client: a
/// relay rejecting uppercase hashtags breaks interop
/// with clients that do not lowercase (the nostr.watch
/// auditor's fixtures, 2026-12-17), and it cannot rewrite
/// a signed event. Uppercase is accepted and indexed
/// lowercased (sqlite_prepared.dart, filter.dart), so
/// `#t` search is case-insensitive. Except
/// kind 2003, where NIP-35 defines `t` as a category and
/// suggests uppercase `HD`/`UHD`, already validated in
/// torrent.dart, kind 30382, where NIP-85 uses `t` as a
/// free-form assertion topic, and the NIP-34 git kinds,
/// where `t` is a free repo/PR/issue label — and `r` is an
/// http(s) web URL — except kind 10002 (relay list), kind
/// 30315, where NIP-38 defines `r` as any URI link (for
/// example `spotify:...`) and status.dart already validates
/// it, kind 9802, where NIP-84 defines `r` as a URL or
/// free source text and highlight.dart already validates
/// it, the NIP-34 git kinds, where `r` is a commit id
/// (git.dart), kind 10067, where NIP-82 defines `r` as a
/// ws(s) relay of the app catalog (software.dart), and kind
/// 37516, where NIP-CC defines `r` as the treasure's
/// preferred ws(s) relay (geocaching.dart).
/// `i` (NIP-73) and `title` (51/52/53/99) are not handled
/// here: they belong to those NIPs. The deprecated NIP-24
/// kind 3 is already validated by contacts.dart (NIP-02).
library;

import 'event.dart';
import 'git.dart';
import 'limits.dart';

/// Whether [value] contains whitespace, with exactly the
/// character set of the RegExp `\s` this replaces (the
/// ECMAScript set: tab..CR, space, NBSP, Ogham space,
/// U+2000..U+200A, line/paragraph separator, narrow NBSP,
/// medium mathematical space, ideographic space and the
/// BOM). The compiled RegExp was still the most expensive
/// check on a typical note: `contains` on it cost ~0.5 us
/// for a short hashtag and ~9.3 us for a 100-character one,
/// against ~0.03 and ~0.3 us for this scan, AOT, alternating
/// rounds (external bench, which also sweeps
/// the whole BMP against the RegExp). Every `t` tag of
/// every event pays this.
bool _hasWhitespace(String value) {
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c <= 0x20) {
      if (c == 0x20 || (c >= 0x09 && c <= 0x0d)) return true;
    } else if (c == 0xa0 ||
        c == 0x1680 ||
        (c >= 0x2000 && c <= 0x200a) ||
        c == 0x2028 ||
        c == 0x2029 ||
        c == 0x202f ||
        c == 0x205f ||
        c == 0x3000 ||
        c == 0xfeff) {
      return true;
    }
  }
  return false;
}

const _textFields = {
  'name',
  'display_name',
  'displayName', // deprecated, see above
  'username', // deprecated, see above
  'about',
  'picture',
  'website',
  'banner',
  'nip05',
  'lud16',
  'lud06',
};

const _urlFields = {'picture', 'website', 'banner'};

bool _isValidWebUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Returns null when [event] is well formed under NIP-24,
/// or a human-readable rejection reason otherwise. Kind 0
/// events get their metadata JSON checked; every kind gets
/// its generic `t` hashtag and `r` web-URL tags checked,
/// except the kinds where another NIP gives those tags a
/// different meaning (see the library documentation).
String? invalidProfileReason(Event event) {
  if (event.kind == 0) {
    final reason = _kind0Reason(event);
    if (reason != null) return reason;
  }
  if (!event.hasTag('t') && !event.hasTag('r')) {
    return null;
  }
  // The kind exceptions are decided once, not per tag (the
  // git-kind set lookup included): 30382's t is the common
  // topic of the NIP-85 assertion (free-form string,
  // already validated in assertions.dart), and the other
  // exceptions are listed in the library documentation.
  final git = isKindGit(event.kind);
  final tApplies = event.kind != 2003 && event.kind != 30382 && !git;
  final rApplies =
      event.kind != 10002 &&
      event.kind != 10067 &&
      event.kind != 37516 &&
      event.kind != 30315 &&
      event.kind != 9802 &&
      !git;
  for (final t in event.tags) {
    if (t.isEmpty) continue;
    if (tApplies && t[0] == 't') {
      if (t.length < 2 || t[1].isEmpty || _hasWhitespace(t[1])) {
        return 'invalid: tag t debe ser hashtag sin espacios '
            '(NIP-24)';
      }
    } else if (rApplies && t[0] == 'r') {
      if (t.length < 2 || !_isValidWebUrl(t[1])) {
        return 'invalid: tag r debe ser URL web http(s) '
            '(NIP-24)';
      }
    }
  }
  return null;
}

String? _kind0Reason(Event event) {
  Object? data;
  try {
    data = boundedJsonDecode(event.content);
  } catch (_) {
    return 'invalid: metadata kind 0 no es JSON (NIP-24)';
  }
  if (data is! Map<String, dynamic>) {
    return 'invalid: metadata kind 0 debe ser un objeto JSON '
        '(NIP-24)';
  }
  for (final field in _textFields) {
    final value = data[field];
    if (value == null) continue;
    if (value is! String) {
      return 'invalid: campo $field de metadata kind 0 debe '
          'ser string (NIP-24)';
    }
    if (_urlFields.contains(field) &&
        value.isNotEmpty &&
        !_isValidWebUrl(value)) {
      return 'invalid: campo $field de metadata kind 0 no es '
          'URL http(s) (NIP-24)';
    }
  }
  final bot = data['bot'];
  if (bot != null && bot is! bool) {
    return 'invalid: campo bot de metadata kind 0 debe ser '
        'booleano (NIP-24)';
  }
  final birthday = data['birthday'];
  if (birthday != null) {
    if (birthday is! Map<String, dynamic>) {
      return 'invalid: campo birthday de metadata kind 0 debe '
          'ser objeto {year, month, day} (NIP-24)';
    }
    for (final key in birthday.keys) {
      if (!const {'year', 'month', 'day'}.contains(key)) {
        return 'invalid: birthday con clave desconocida '
            '"$key", solo year/month/day (NIP-24)';
      }
    }
    int? partValue(String key, int min, int max) {
      final value = birthday[key];
      if (value == null) return null;
      // JSON may carry 1990.0: valid if it is an exact integer.
      // JSON may carry 1990.0: fine if it is an exact integer.
      if (value is! num || value != value.roundToDouble()) {
        return -1;
      }
      final intValue = value.toInt();
      return intValue >= min && intValue <= max ? intValue : -1;
    }

    final year = partValue('year', 0, 9999);
    final month = partValue('month', 1, 12);
    final day = partValue('day', 1, 31);
    if (year == -1 || month == -1 || day == -1) {
      return 'invalid: birthday fuera de rango, year 0-9999, '
          'month 1-12, day 1-31 enteros (NIP-24)';
    }
    if (year != null && month != null && day != null) {
      final date = DateTime.utc(year, month, day);
      if (date.year != year || date.month != month || date.day != day) {
        return 'invalid: birthday no es una fecha real (NIP-24)';
      }
    }
  }
  return null;
}
