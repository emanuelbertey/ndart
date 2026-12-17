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

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _datePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
final _unix = RegExp(r'^\d+$');
final _geohash = RegExp(r'^[0-9bcdefghjkmnpqrstuvwxyz]+$');
final _tzid = RegExp(r'^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$');

bool _isValidRelayUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _isValidHttpUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// `kind:pubkey:d` coordinate with kind in [kinds] and a
/// non-empty `d` (which may contain ':'), or null when it
/// is not a coordinate of those kinds. Returns the
/// coordinate's pubkey.
String? _coordinatePubkey(String value, Set<int> kinds) {
  final i1 = value.indexOf(':');
  if (i1 <= 0) return null;
  final i2 = value.indexOf(':', i1 + 1);
  if (i2 < 0 || i2 == value.length - 1) return null;
  final kind = int.tryParse(value.substring(0, i1));
  if (kind == null || !kinds.contains(kind)) return null;
  final pubkey = value.substring(i1 + 1, i2);
  return _hex64.hasMatch(pubkey) ? pubkey : null;
}

/// Returns why [event] is an invalid NIP-52 calendar
/// event, or null when it is not a calendar kind
/// (31922/31923/31924/31925) or when it is well formed.
/// The returned text is the rejection reason sent back
/// to the client; it names the broken tag and rule.
String? invalidCalendarReason(Event event) {
  switch (event.kind) {
    case 31922:
      return _eventReason(event, byDate: true);
    case 31923:
      return _eventReason(event, byDate: false);
    case 31924:
      return _calendarReason(event);
    case 31925:
      return _rsvpReason(event);
    default:
      return null;
  }
}

List<List<String>> _tags(Event event, String name) => [
      for (final t in event.tags)
        if (t.isNotEmpty && t[0] == name) t
    ];

/// Exactly one [name] tag with a non-empty value; a
/// reason otherwise.
String? _singleRequired(Event event, String name) {
  final found = _tags(event, name);
  if (found.length != 1 ||
      found.single.length < 2 ||
      found.single[1].trim().isEmpty) {
    return 'invalid: kind ${event.kind} exige exactamente un '
        'tag $name no vacío (NIP-52)';
  }
  return null;
}

/// At most one [name] tag; when present, a non-empty
/// value.
String? _singleOptional(Event event, String name) {
  final found = _tags(event, name);
  if (found.length > 1 ||
      (found.isNotEmpty &&
          (found.single.length < 2 || found.single[1].trim().isEmpty))) {
    return 'invalid: tag $name duplicado o vacío en kind '
        '${event.kind} (NIP-52)';
  }
  return null;
}

/// Required `title`, with the deprecated `name` as the
/// only fallback.
String? _titleReason(Event event) {
  final titleReason = _singleOptional(event, 'title');
  if (titleReason != null) return titleReason;
  final nameReason = _singleOptional(event, 'name');
  if (nameReason != null) return nameReason;
  if (_tags(event, 'title').isEmpty && _tags(event, 'name').isEmpty) {
    return 'invalid: kind ${event.kind} exige tag title '
        '(NIP-52)';
  }
  return null;
}

/// Repeated `a` tags to coordinates of [kinds], without
/// repeating a coordinate and with a ws(s) relay hint
/// when one is present.
String? _aReferencesReason(Event event, Set<int> kinds) {
  final seen = <String>{};
  for (final t in _tags(event, 'a')) {
    if (t.length < 2 || _coordinatePubkey(t[1], kinds) == null) {
      return 'invalid: tag a de kind ${event.kind} debe ser '
          'coordenada ${kinds.join('/')}:pubkey:d (NIP-52)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_isValidRelayUrl(t[2])) {
      return 'invalid: relay hint del tag a de kind '
          '${event.kind} no es ws(s) (NIP-52)';
    }
    if (!seen.add(t[1])) {
      return 'invalid: tag a repetido en kind ${event.kind} '
          '(NIP-52)';
    }
  }
  return null;
}

String? _eventReason(Event event, {required bool byDate}) {
  var reason = _singleRequired(event, 'd') ?? _titleReason(event);
  if (reason != null) return reason;

  for (final name in ['summary', 'image', 'g']) {
    reason = _singleOptional(event, name);
    if (reason != null) return reason;
  }
  final image = _tags(event, 'image');
  if (image.isNotEmpty && !_isValidHttpUrl(image.single[1])) {
    return 'invalid: tag image de evento de calendario no es '
        'URL http(s) (NIP-52)';
  }
  final geohash = _tags(event, 'g');
  if (geohash.isNotEmpty && !_geohash.hasMatch(geohash.single[1])) {
    return 'invalid: tag g de evento de calendario no es '
        'geohash (NIP-52)';
  }
  for (final t in _tags(event, 'location')) {
    if (t.length < 2 || t[1].trim().isEmpty) {
      return 'invalid: tag location vacío en evento de '
          'calendario (NIP-52)';
    }
  }
  for (final t in _tags(event, 't')) {
    if (t.length < 2 || t[1].isEmpty || t[1].contains(RegExp(r'\s'))) {
      return 'invalid: tag t no es hashtag en evento de '
          'calendario (NIP-52)';
    }
  }
  for (final t in _tags(event, 'r')) {
    if (t.length < 2 || !_isValidHttpUrl(t[1])) {
      return 'invalid: tag r de evento de calendario no es URL '
          'http(s) (NIP-52)';
    }
  }
  // Participants: unique hex64 p tags, ws(s) hint, free role.
  final participants = <String>{};
  for (final t in _tags(event, 'p')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: participante p de evento de calendario '
          'no es pubkey hex64 (NIP-52)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_isValidRelayUrl(t[2])) {
      return 'invalid: relay hint del participante p no es '
          'ws(s) (NIP-52)';
    }
    if (!participants.add(t[1])) {
      return 'invalid: participante p repetido en evento de '
          'calendario (NIP-52)';
    }
  }
  // Inclusion request: a tags only to 31924 calendars.
  reason = _aReferencesReason(event, {31924});
  if (reason != null) return reason;

  return byDate ? _dateEventReason(event) : _timeEventReason(event);
}

/// Whether [value] is a real ISO date (the month/day
/// exist, leap years included).
bool _isRealDate(String value) {
  final m = _datePattern.firstMatch(value);
  if (m == null) return false;
  final year = int.parse(m[1]!);
  final month = int.parse(m[2]!);
  final day = int.parse(m[3]!);
  if (month < 1 || month > 12 || day < 1) return false;
  final isLeapYear = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
  const days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return day <= days[month - 1] + (month == 2 && isLeapYear ? 1 : 0);
}

String? _dateEventReason(Event event) {
  final reason =
      _singleRequired(event, 'start') ?? _singleOptional(event, 'end');
  if (reason != null) return reason;
  final start = _tags(event, 'start').single[1];
  if (!_isRealDate(start)) {
    return 'invalid: start de kind 31922 debe ser fecha ISO '
        'YYYY-MM-DD real (NIP-52)';
  }
  final ends = _tags(event, 'end');
  if (ends.isNotEmpty) {
    final end = ends.single[1];
    // Valid ISO dates sort lexicographically; end is exclusive.
    if (!_isRealDate(end) || end.compareTo(start) <= 0) {
      return 'invalid: end de kind 31922 debe ser fecha ISO '
          'posterior a start, es exclusivo (NIP-52)';
    }
  }
  return null;
}

String? _timeEventReason(Event event) {
  var reason = _singleRequired(event, 'start') ??
      _singleOptional(event, 'end') ??
      _singleOptional(event, 'start_tzid') ??
      _singleOptional(event, 'end_tzid');
  if (reason != null) return reason;
  for (final name in ['start_tzid', 'end_tzid']) {
    final tz = _tags(event, name);
    if (tz.isNotEmpty && !_tzid.hasMatch(tz.single[1])) {
      return 'invalid: $name de kind 31923 no es identificador '
          'IANA (NIP-52)';
    }
  }
  final startText = _tags(event, 'start').single[1];
  if (!_unix.hasMatch(startText)) {
    return 'invalid: start de kind 31923 debe ser timestamp '
        'unix en segundos (NIP-52)';
  }
  final start = int.parse(startText);
  int? end;
  final ends = _tags(event, 'end');
  if (ends.isNotEmpty) {
    if (!_unix.hasMatch(ends.single[1])) {
      return 'invalid: end de kind 31923 debe ser timestamp '
          'unix en segundos (NIP-52)';
    }
    end = int.parse(ends.single[1]);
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
  // years that would be thousands of tags.
  final dayTags = _tags(event, 'D');
  if (dayTags.isEmpty) {
    return 'invalid: kind 31923 exige tag D de día '
        '(NIP-52)';
  }
  final startDay = start ~/ 86400;
  final maxDay = (end ?? start) ~/ 86400;
  final seenDays = <int>{};
  for (final t in dayTags) {
    final day = t.length >= 2 && _unix.hasMatch(t[1]) ? int.parse(t[1]) : null;
    if (day == null || day < startDay || day > maxDay) {
      return 'invalid: tag D de kind 31923 fuera del tramo '
          'start/end (NIP-52)';
    }
    if (!seenDays.add(day)) {
      return 'invalid: tag D repetido en kind 31923 (NIP-52)';
    }
  }
  if (!seenDays.contains(startDay)) {
    return 'invalid: tag D de kind 31923 no cubre el día de '
        'start (NIP-52)';
  }
  return null;
}

String? _calendarReason(Event event) {
  final reason = _singleRequired(event, 'd') ??
      _titleReason(event) ??
      _singleOptional(event, 'summary') ??
      _singleOptional(event, 'description') ??
      _singleOptional(event, 'image');
  if (reason != null) return reason;
  final image = _tags(event, 'image');
  if (image.isNotEmpty && !_isValidHttpUrl(image.single[1])) {
    return 'invalid: tag image de calendario 31924 no es URL '
        'http(s) (NIP-52)';
  }
  // Collection: a tags only to 31922/31923 events.
  return _aReferencesReason(event, {31922, 31923});
}

String? _rsvpReason(Event event) {
  final reason = _singleRequired(event, 'd') ??
      _singleRequired(event, 'status') ??
      _singleOptional(event, 'fb');
  if (reason != null) return reason;
  final status = _tags(event, 'status').single[1];
  if (!const {'accepted', 'declined', 'tentative'}.contains(status)) {
    return 'invalid: status de RSVP 31925 debe ser accepted, '
        'declined o tentative (NIP-52)';
  }
  final fb = _tags(event, 'fb');
  if (fb.isNotEmpty && !const {'free', 'busy'}.contains(fb.single[1])) {
    return 'invalid: fb de RSVP 31925 debe ser free o busy '
        '(NIP-52)';
  }
  // With declined the spec says to omit or ignore fb: it
  // is accepted and the client ignores it; a readable
  // RSVP is not rejected over it.

  final references = _tags(event, 'a');
  if (references.length != 1) {
    return 'invalid: RSVP 31925 exige exactamente un tag a al '
        'evento de calendario (NIP-52)';
  }
  final eventAuthor = _coordinatePubkey(
      references.single.length >= 2 ? references.single[1] : '',
      {31922, 31923});
  if (eventAuthor == null) {
    return 'invalid: tag a de RSVP 31925 debe ser coordenada '
        '31922/31923:pubkey:d (NIP-52)';
  }
  final a = references.single;
  if (a.length >= 3 && a[2].isNotEmpty && !_isValidRelayUrl(a[2])) {
    return 'invalid: relay hint del tag a de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }

  final eTags = _tags(event, 'e');
  if (eTags.length > 1 ||
      (eTags.isNotEmpty &&
          (eTags.single.length < 2 || !_hex64.hasMatch(eTags.single[1])))) {
    return 'invalid: tag e de RSVP 31925 debe ser único y hex64 '
        '(NIP-52)';
  }
  if (eTags.isNotEmpty &&
      eTags.single.length >= 3 &&
      eTags.single[2].isNotEmpty &&
      !_isValidRelayUrl(eTags.single[2])) {
    return 'invalid: relay hint del tag e de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }

  // Optional p: the author of the answered event, the one
  // in the a coordinate; any other p would make the RSVP
  // show up in the queries of someone who organized
  // nothing.
  final pTags = _tags(event, 'p');
  if (pTags.length > 1 ||
      (pTags.isNotEmpty &&
          (pTags.single.length < 2 || pTags.single[1] != eventAuthor))) {
    return 'invalid: tag p de RSVP 31925 debe ser único y el '
        'autor del evento de la coordenada a (NIP-52)';
  }
  if (pTags.isNotEmpty &&
      pTags.single.length >= 3 &&
      pTags.single[2].isNotEmpty &&
      !_isValidRelayUrl(pTags.single[2])) {
    return 'invalid: relay hint del tag p de RSVP 31925 no es '
        'ws(s) (NIP-52)';
  }
  return null;
}
