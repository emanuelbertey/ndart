/// NIP-52 calendar events, relay side: date-based event
/// kind 31922 (all day, `start`/`end` as ISO YYYY-MM-DD,
/// `end` exclusive), time-based event kind 31923
/// (`start`/`end` as unix timestamps, `end` exclusive,
/// `start_tzid`/`end_tzid` IANA identifiers and a `D`
/// day-granularity tag for `#D` queries), calendar
/// kind 31924 (a collection with `a` tags pointing at
/// 31922/31923 events; an event can ask to join a calendar
/// with an `a` tag to 31924) and RSVP kind 31925 (`a` to
/// the event, `status` accepted/declined/tentative,
/// optional `fb` free/busy). All four are addressable:
/// replacement by author+kind+`d` and the `#d`/`#D`/`#a`/
/// `#p`/`#t`/`#g` filters are already handled by
/// NIP-01/SQLite.
///
/// The relay validates the shape and stores/forwards; it
/// does not decide who may attend or what happens if the
/// event changes after an RSVP (the spec leaves that to
/// the client/organizer), nor does it require the event
/// referenced by a calendar/RSVP to exist on this relay:
/// it may arrive later or live on another one. The
/// deprecated `name` tag is accepted when `title` is
/// missing (old clients still write it; the spec says to
/// read it in that case).
library;

import 'event.dart';
import 'hex.dart';
import 'relay_url.dart';

/// Whether [value] is empty after `trim`, scanned without
/// copying it. The character set is exactly Dart's `trim`
/// set, swept against `trim().isEmpty` over the whole BMP
/// (external bench).
bool _isBlank(String value) {
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final space =
        c == 0x20 ||
        (c >= 0x09 && c <= 0x0d) ||
        c == 0x85 ||
        c == 0xa0 ||
        c == 0x1680 ||
        (c >= 0x2000 && c <= 0x200a) ||
        c == 0x2028 ||
        c == 0x2029 ||
        c == 0x202f ||
        c == 0x205f ||
        c == 0x3000 ||
        c == 0xfeff;
    if (!space) return false;
  }
  return true;
}

/// Whether [value] contains whitespace, with exactly the
/// character set of the RegExp `\s` this replaces (the
/// ECMAScript set, as in direct_message.dart).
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

/// Whether [text] is an http/https URL with a host. The
/// common shape (lowercase scheme, plain host, optional
/// digit port, printable ASCII path) is accepted by
/// scanning, like the shared relay-URL scan; anything
/// outside it falls back to `Uri.tryParse`, so acceptance
/// is unchanged.
bool _isHttpUrl(String text) {
  var i = 0;
  if (text.startsWith('https://')) {
    i = 8;
  } else if (text.startsWith('http://')) {
    i = 7;
  } else {
    return _isHttpUrlSlow(text);
  }
  final start = i;
  var colonPos = -1;
  var portDigits = 0;
  for (; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x2f || c == 0x3f || c == 0x23) break; // / ? #
    if (c == 0x3a) {
      // :
      if (colonPos != -1) return _isHttpUrlSlow(text);
      colonPos = i;
      continue;
    }
    if (colonPos != -1) {
      if (c < 0x30 || c > 0x39) return _isHttpUrlSlow(text);
      if (++portDigits > 5) return _isHttpUrlSlow(text);
      continue;
    }
    final hostChar =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        c == 0x2d || // -
        c == 0x2e || // .
        c == 0x5f; // _
    if (!hostChar) return _isHttpUrlSlow(text);
  }
  final hostEnd = colonPos != -1 ? colonPos : i;
  if (hostEnd == start) return _isHttpUrlSlow(text);
  if (colonPos != -1) {
    if (portDigits == 0) return _isHttpUrlSlow(text);
    var port = 0;
    for (var j = colonPos + 1; j < i; j++) {
      port = port * 10 + (text.codeUnitAt(j) - 0x30);
    }
    if (port > 65535) return _isHttpUrlSlow(text);
  }
  for (var j = i; j < text.length; j++) {
    final c = text.codeUnitAt(j);
    if (c < 0x21 || c > 0x7e) return _isHttpUrlSlow(text);
    if (c == 0x25 || // %
        c == 0x5c || // backslash
        c == 0x5e || // ^
        c == 0x60 || // `
        c == 0x7b || // {
        c == 0x7d || // }
        c == 0x7c || // |
        c == 0x3c || // <
        c == 0x3e || // >
        c == 0x22 || // "
        c == 0x5b || // [
        c == 0x5d) {
      // ]
      return _isHttpUrlSlow(text);
    }
  }
  return true;
}

bool _isHttpUrlSlow(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Whether [value] is a geohash (the
/// `^[0-9bcdefghjkmnpqrstuvwxyz]+$` RegExp this replaces:
/// digits, then b-z without a, i, l, o), scanned in place.
bool _isGeohash(String value) {
  if (value.isEmpty) return false;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final ok =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x62 && c <= 0x7a && c != 0x69 && c != 0x6c && c != 0x6f);
    if (!ok) return false;
  }
  return true;
}

/// Whether [value] is an IANA tzid (the
/// `^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$` RegExp
/// this replaces), scanned in place.
bool _isTzid(String value) {
  if (value.isEmpty) return false;
  final first = value.codeUnitAt(0);
  if (!((first >= 0x41 && first <= 0x5a) || (first >= 0x61 && first <= 0x7a))) {
    return false;
  }
  var segment = 1; // chars in the current segment
  for (var i = 1; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c == 0x2f) {
      // /
      if (segment == 0) return false;
      segment = 0;
      continue;
    }
    final ok =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        c == 0x5f || // _
        c == 0x2b || // +
        c == 0x2d; // -
    if (!ok) return false;
    segment++;
  }
  return segment > 0;
}

/// The value of a unix timestamp (the `^\d+$` RegExp plus
/// `int.parse` this replaces), or null when [value] is not
/// all digits. A digit string too long for an int still
/// goes through `int.parse`, so it throws exactly as
/// before.
int? _unixValue(String value) {
  if (value.isEmpty) return null;
  if (value.length >= 19) {
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) return null;
    }
    return int.parse(value);
  }
  var result = 0;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return null;
    result = result * 10 + (c - 0x30);
  }
  return result;
}

/// Whether [value] is a real ISO date YYYY-MM-DD (the
/// month/day exist, leap years included), scanned in
/// place instead of the RegExp plus three `int.parse`
/// substrings this replaces.
bool _isRealDate(String value) {
  if (value.length != 10 ||
      value.codeUnitAt(4) != 0x2d ||
      value.codeUnitAt(7) != 0x2d) {
    return false;
  }
  var year = 0;
  var month = 0;
  var day = 0;
  for (var i = 0; i < 10; i++) {
    if (i == 4 || i == 7) continue;
    final c = value.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return false;
    final digit = c - 0x30;
    if (i < 4) {
      year = year * 10 + digit;
    } else if (i < 7) {
      month = month * 10 + digit;
    } else {
      day = day * 10 + digit;
    }
  }
  if (month < 1 || month > 12 || day < 1) return false;
  final isLeapYear = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
  const days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return day <= days[month - 1] + (month == 2 && isLeapYear ? 1 : 0);
}

/// Start index of the pubkey in a `kind:pubkey:d`
/// coordinate with kind [kindA] or [kindB] (pass the same
/// kind twice for one) and a non-empty `d` (which may
/// contain ':'), or -1 when it is not such a coordinate.
/// Scanned in place: the kind is read digit by digit when
/// it is plain digits, and anything else (`+31924`,
/// ` 31924`, `0x7cb4`) still goes through `int.tryParse`
/// on the substring, so acceptance is unchanged.
int _coordinatePubkeyStart(String value, int kindA, int kindB) {
  final i1 = value.indexOf(':');
  if (i1 <= 0) return -1;
  final i2 = value.indexOf(':', i1 + 1);
  if (i2 < 0 || i2 == value.length - 1 || i2 - i1 != 65) return -1;
  int? kind;
  if (i1 <= 9) {
    var parsed = 0;
    var digits = true;
    for (var i = 0; i < i1; i++) {
      final c = value.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) {
        digits = false;
        break;
      }
      parsed = parsed * 10 + (c - 0x30);
    }
    if (digits) kind = parsed;
  }
  kind ??= int.tryParse(value.substring(0, i1));
  if (kind != kindA && kind != kindB) return -1;
  for (var i = i1 + 1; i < i2; i++) {
    final c = value.codeUnitAt(i);
    if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
      return -1;
    }
  }
  return i1 + 1;
}

/// Exactly one [name] tag with a non-empty value; a
/// reason otherwise. [count]/[tag] come from the single
/// walk in [invalidCalendarReason].
String? _requiredReason(int count, List<String>? tag, int kind, String name) {
  if (count != 1 || tag!.length < 2 || _isBlank(tag[1])) {
    return 'invalid: kind $kind exige exactamente un '
        'tag $name no vacío (NIP-52)';
  }
  return null;
}

/// At most one [name] tag; when present, a non-empty
/// value.
String? _optionalReason(int count, List<String>? tag, int kind, String name) {
  if (count > 1 || (tag != null && (tag.length < 2 || _isBlank(tag[1])))) {
    return 'invalid: tag $name duplicado o vacío en kind '
        '$kind (NIP-52)';
  }
  return null;
}

/// Returns why [event] is an invalid NIP-52 calendar
/// event, or null when it is not a calendar kind
/// (31922/31923/31924/31925) or when it is well formed.
/// The returned text is the rejection reason sent back
/// to the client; it names the broken tag and rule.
///
/// The tag list is walked once in place instead of
/// building a fresh list per tag name looked up (a full
/// kind 31923 paid some fifteen lookups), ids, dates,
/// timestamps, geohash and tzid are scanned instead of
/// RegExp-matched, relay hints go through the shared
/// [isValidRelayUrl] scan and image/`r` URLs through the
/// analogous http(s) scan above (both fall back to
/// `Uri.tryParse` outside the common shape, so acceptance
/// is unchanged), and blank values are scanned instead of
/// `trim`-copied: a full 31923 measured ~18.3 -> ~2.7 us,
/// a minimal 31922 ~1.63 -> ~0.21 us, a 31924 with five
/// hinted `a` ~11.5 -> ~2.3 us, a full RSVP ~5.2 ->
/// ~1.1 us and a 31923 with ten hinted `p` ~24.0 ->
/// ~4.0 us, AOT, alternating rounds
/// (external bench, which also sweeps old
/// against new over 256,972 cases with the same reasons,
/// including the whole BMP as blank title, hashtag and
/// geohash).
/// Counts and first failures are judged afterwards in
/// the original precedence, whatever the tag order.
String? invalidCalendarReason(Event event) {
  final kind = event.kind;
  if (kind < 31922 || kind > 31925) return null;
  final isEvent = kind <= 31923;
  final isRsvp = kind == 31925;

  var dCount = 0;
  List<String>? dTag;
  var titleCount = 0;
  List<String>? titleTag;
  var nameCount = 0;
  List<String>? nameTag;
  var summaryCount = 0;
  List<String>? summaryTag;
  var descriptionCount = 0;
  List<String>? descriptionTag;
  var imageCount = 0;
  List<String>? imageTag;
  var gCount = 0;
  List<String>? gTag;
  var startCount = 0;
  List<String>? startTag;
  var endCount = 0;
  List<String>? endTag;
  var startTzCount = 0;
  List<String>? startTzTag;
  var endTzCount = 0;
  List<String>? endTzTag;
  var statusCount = 0;
  List<String>? statusTag;
  var fbCount = 0;
  List<String>? fbTag;
  var aCount = 0;
  List<String>? aTag;
  var eCount = 0;
  List<String>? eTag;
  var pCount = 0;
  List<String>? pTag;
  String? locationFailure;
  String? tFailure;
  String? rFailure;
  String? pFailure;
  String? aFailure;
  Set<String>? participants;
  Set<String>? seenA;

  for (final t in event.tags) {
    if (t.isEmpty) continue;
    switch (t[0]) {
      case 'd':
        dCount++;
        dTag ??= t;
      case 'title':
        titleCount++;
        titleTag ??= t;
      case 'name':
        nameCount++;
        nameTag ??= t;
      case 'summary':
        summaryCount++;
        summaryTag ??= t;
      case 'description':
        descriptionCount++;
        descriptionTag ??= t;
      case 'image':
        imageCount++;
        imageTag ??= t;
      case 'g':
        gCount++;
        gTag ??= t;
      case 'start':
        startCount++;
        startTag ??= t;
      case 'end':
        endCount++;
        endTag ??= t;
      case 'start_tzid':
        startTzCount++;
        startTzTag ??= t;
      case 'end_tzid':
        endTzCount++;
        endTzTag ??= t;
      case 'status':
        statusCount++;
        statusTag ??= t;
      case 'fb':
        fbCount++;
        fbTag ??= t;
      case 'location':
        if (isEvent &&
            locationFailure == null &&
            (t.length < 2 || _isBlank(t[1]))) {
          locationFailure =
              'invalid: tag location vacío en evento de '
              'calendario (NIP-52)';
        }
      case 't':
        if (isEvent &&
            tFailure == null &&
            (t.length < 2 || t[1].isEmpty || _hasWhitespace(t[1]))) {
          tFailure =
              'invalid: tag t no es hashtag en evento de '
              'calendario (NIP-52)';
        }
      case 'r':
        if (isEvent &&
            rFailure == null &&
            (t.length < 2 || !_isHttpUrl(t[1]))) {
          rFailure =
              'invalid: tag r de evento de calendario no es URL '
              'http(s) (NIP-52)';
        }
      case 'p':
        if (isRsvp) {
          pCount++;
          pTag ??= t;
        } else if (isEvent && pFailure == null) {
          // Participants: unique hex64 p tags, ws(s) hint,
          // free role.
          if (t.length < 2 || !isLowercaseHex(t[1], 64)) {
            pFailure =
                'invalid: participante p de evento de calendario '
                'no es pubkey hex64 (NIP-52)';
          } else if (t.length >= 3 &&
              t[2].isNotEmpty &&
              !isValidRelayUrl(t[2])) {
            pFailure =
                'invalid: relay hint del participante p no es '
                'ws(s) (NIP-52)';
          } else if (!(participants ??= <String>{}).add(t[1])) {
            pFailure =
                'invalid: participante p repetido en evento de '
                'calendario (NIP-52)';
          }
        }
      case 'a':
        if (isRsvp) {
          aCount++;
          aTag ??= t;
        } else if (aFailure == null) {
          // Inclusion request (events: a to 31924
          // calendars) or collection (31924: a to
          // 31922/31923 events), without repeating a
          // coordinate and with a ws(s) relay hint when
          // one is present.
          final kindA = isEvent ? 31924 : 31922;
          final kindB = isEvent ? 31924 : 31923;
          if (t.length < 2 || _coordinatePubkeyStart(t[1], kindA, kindB) < 0) {
            aFailure =
                'invalid: tag a de kind $kind debe ser '
                'coordenada ${isEvent ? '31924' : '31922/31923'}'
                ':pubkey:d (NIP-52)';
          } else if (t.length >= 3 &&
              t[2].isNotEmpty &&
              !isValidRelayUrl(t[2])) {
            aFailure =
                'invalid: relay hint del tag a de kind '
                '$kind no es ws(s) (NIP-52)';
          } else if (!(seenA ??= <String>{}).add(t[1])) {
            aFailure =
                'invalid: tag a repetido en kind $kind '
                '(NIP-52)';
          }
        }
      case 'e':
        if (isRsvp) {
          eCount++;
          eTag ??= t;
        }
    }
  }

  // Required `title`, with the deprecated `name` as the
  // only fallback.
  String? titleReason() {
    final reason =
        _optionalReason(titleCount, titleTag, kind, 'title') ??
        _optionalReason(nameCount, nameTag, kind, 'name');
    if (reason != null) return reason;
    if (titleCount == 0 && nameCount == 0) {
      return 'invalid: kind $kind exige tag title '
          '(NIP-52)';
    }
    return null;
  }

  if (isEvent) {
    final reason =
        _requiredReason(dCount, dTag, kind, 'd') ??
        titleReason() ??
        _optionalReason(summaryCount, summaryTag, kind, 'summary') ??
        _optionalReason(imageCount, imageTag, kind, 'image') ??
        _optionalReason(gCount, gTag, kind, 'g');
    if (reason != null) return reason;
    if (imageTag != null && !_isHttpUrl(imageTag[1])) {
      return 'invalid: tag image de evento de calendario no es '
          'URL http(s) (NIP-52)';
    }
    if (gTag != null && !_isGeohash(gTag[1])) {
      return 'invalid: tag g de evento de calendario no es '
          'geohash (NIP-52)';
    }
    final repeated = locationFailure ?? tFailure ?? rFailure ?? pFailure;
    if (repeated != null) return repeated;
    if (aFailure != null) return aFailure;

    if (kind == 31922) {
      final dateReason =
          _requiredReason(startCount, startTag, kind, 'start') ??
          _optionalReason(endCount, endTag, kind, 'end');
      if (dateReason != null) return dateReason;
      final start = startTag![1];
      if (!_isRealDate(start)) {
        return 'invalid: start de kind 31922 debe ser fecha ISO '
            'YYYY-MM-DD real (NIP-52)';
      }
      if (endTag != null) {
        final end = endTag[1];
        // Valid ISO dates sort lexicographically; end is
        // exclusive.
        if (!_isRealDate(end) || end.compareTo(start) <= 0) {
          return 'invalid: end de kind 31922 debe ser fecha ISO '
              'posterior a start, es exclusivo (NIP-52)';
        }
      }
      return null;
    }

    final timeReason =
        _requiredReason(startCount, startTag, kind, 'start') ??
        _optionalReason(endCount, endTag, kind, 'end') ??
        _optionalReason(startTzCount, startTzTag, kind, 'start_tzid') ??
        _optionalReason(endTzCount, endTzTag, kind, 'end_tzid');
    if (timeReason != null) return timeReason;
    if (startTzTag != null && !_isTzid(startTzTag[1])) {
      return 'invalid: start_tzid de kind 31923 no es identificador '
          'IANA (NIP-52)';
    }
    if (endTzTag != null && !_isTzid(endTzTag[1])) {
      return 'invalid: end_tzid de kind 31923 no es identificador '
          'IANA (NIP-52)';
    }
    final start = _unixValue(startTag![1]);
    if (start == null) {
      return 'invalid: start de kind 31923 debe ser timestamp '
          'unix en segundos (NIP-52)';
    }
    int? end;
    if (endTag != null) {
      end = _unixValue(endTag[1]);
      if (end == null) {
        return 'invalid: end de kind 31923 debe ser timestamp '
            'unix en segundos (NIP-52)';
      }
      if (end <= start) {
        return 'invalid: end de kind 31923 debe ser posterior a '
            'start, es exclusivo (NIP-52)';
      }
    }
    // D: day granularity floor(unix/86400) for #D queries.
    // It must cover the start day and no D may fall outside
    // the span (the end day is allowed, as clients include
    // it when iterating start..end); covering every day in
    // between is a spec SHOULD, and on an event spanning
    // years that would be thousands of tags. Walked again
    // in place now that the span is known.
    final startDay = start ~/ 86400;
    final maxDay = (end ?? start) ~/ 86400;
    Set<int>? seenDays;
    for (final t in event.tags) {
      if (t.isEmpty || t[0] != 'D') continue;
      final day = t.length >= 2 ? _unixValue(t[1]) : null;
      if (day == null || day < startDay || day > maxDay) {
        return 'invalid: tag D de kind 31923 fuera del tramo '
            'start/end (NIP-52)';
      }
      if (!(seenDays ??= <int>{}).add(day)) {
        return 'invalid: tag D repetido en kind 31923 (NIP-52)';
      }
    }
    if (seenDays == null) {
      return 'invalid: kind 31923 exige tag D de día '
          '(NIP-52)';
    }
    if (!seenDays.contains(startDay)) {
      return 'invalid: tag D de kind 31923 no cubre el día de '
          'start (NIP-52)';
    }
    return null;
  }

  if (kind == 31924) {
    final reason =
        _requiredReason(dCount, dTag, kind, 'd') ??
        titleReason() ??
        _optionalReason(summaryCount, summaryTag, kind, 'summary') ??
        _optionalReason(
          descriptionCount,
          descriptionTag,
          kind,
          'description',
        ) ??
        _optionalReason(imageCount, imageTag, kind, 'image');
    if (reason != null) return reason;
    if (imageTag != null && !_isHttpUrl(imageTag[1])) {
      return 'invalid: tag image de calendario 31924 no es URL '
          'http(s) (NIP-52)';
    }
    return aFailure;
  }

  // RSVP 31925.
  final reason =
      _requiredReason(dCount, dTag, kind, 'd') ??
      _requiredReason(statusCount, statusTag, kind, 'status') ??
      _optionalReason(fbCount, fbTag, kind, 'fb');
  if (reason != null) return reason;
  final status = statusTag![1];
  if (status != 'accepted' && status != 'declined' && status != 'tentative') {
    return 'invalid: status de RSVP 31925 debe ser accepted, '
        'declined o tentative (NIP-52)';
  }
  if (fbTag != null && fbTag[1] != 'free' && fbTag[1] != 'busy') {
    return 'invalid: fb de RSVP 31925 debe ser free o busy '
        '(NIP-52)';
  }
  // With declined the spec says to omit or ignore fb: it
  // is accepted and the client ignores it; a readable
  // RSVP is not rejected over it.

  if (aCount != 1) {
    return 'invalid: RSVP 31925 exige exactamente un tag a al '
        'evento de calendario (NIP-52)';
  }
  final a = aTag!;
  final pubkeyStart = a.length >= 2
      ? _coordinatePubkeyStart(a[1], 31922, 31923)
      : -1;
  if (pubkeyStart < 0) {
    return 'invalid: tag a de RSVP 31925 debe ser coordenada '
        '31922/31923:pubkey:d (NIP-52)';
  }
  final eventAuthor = a[1].substring(pubkeyStart, pubkeyStart + 64);
  if (a.length >= 3 && a[2].isNotEmpty && !isValidRelayUrl(a[2])) {
    return 'invalid: relay hint del tag a de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }

  if (eCount > 1 ||
      (eTag != null && (eTag.length < 2 || !isLowercaseHex(eTag[1], 64)))) {
    return 'invalid: tag e de RSVP 31925 debe ser único y hex64 '
        '(NIP-52)';
  }
  if (eTag != null &&
      eTag.length >= 3 &&
      eTag[2].isNotEmpty &&
      !isValidRelayUrl(eTag[2])) {
    return 'invalid: relay hint del tag e de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }

  // Optional p: the author of the answered event, the one
  // in the a coordinate; any other p would make the RSVP
  // show up in the queries of someone who organized
  // nothing.
  if (pCount > 1 ||
      (pTag != null && (pTag.length < 2 || pTag[1] != eventAuthor))) {
    return 'invalid: tag p de RSVP 31925 debe ser único y el '
        'autor del evento de la coordenada a (NIP-52)';
  }
  if (pTag != null &&
      pTag.length >= 3 &&
      pTag[2].isNotEmpty &&
      !isValidRelayUrl(pTag[2])) {
    return 'invalid: relay hint del tag p de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }
  return null;
}
