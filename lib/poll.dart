/// NIP-88 polls, relay side: poll kind 1068 (content = the
/// question, `option` tags [alphanumeric id, label] without
/// repeats, `relay` ws(s) tags where responses are expected,
/// `polltype` singlechoice|multiplechoice — no tag means
/// singlechoice — and `endsAt` as the unix closing
/// timestamp) and response kind 1018 (one `e` tag pointing
/// at the poll and one or more `response` tags with the
/// chosen option id).
///
/// The relay validates the shape and stores/broadcasts; it
/// does not count votes: counting is the client's job (one
/// vote per pubkey, the one with the highest created_at
/// inside the limit, first response in singlechoice, first
/// per id in multiplechoice, undeclared ids ignored). The
/// referenced poll is not required to live on this relay,
/// nor the response to arrive before `endsAt`: a response
/// may reach a relay where the poll is not stored yet, and
/// the spec says to ignore out-of-limit votes when
/// counting, not to reject them.
library;

import 'event.dart';
import 'hex.dart';
import 'relay_url.dart';

/// Whether [value] is empty after `trim`, scanned without
/// copying it. The character set is exactly Dart's `trim`
/// set, swept against the old `trim().isEmpty` over the
/// whole BMP (external bench). Scanning stops
/// at the first non-whitespace character, so an ordinary
/// question costs one look.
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

/// Whether [value] is a poll option id: one or more ASCII
/// letters/digits (the `^[A-Za-z0-9]+$` RegExp this
/// replaces), scanned in place.
bool _isOptionId(String value) {
  if (value.isEmpty) return false;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final ok =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a);
    if (!ok) return false;
  }
  return true;
}

/// Returns null when [event] is neither a poll nor a poll
/// response, or when it is well formed; otherwise returns
/// the rejection reason for the relay to send back.
///
/// The tag list is walked in place per group instead of
/// building a fresh list per tag name, option ids and the
/// response `e` id are scanned instead of RegExp-matched
/// and relay URLs go through the shared [isValidRelayUrl]
/// scan (outside the common shape it falls back to
/// `Uri.tryParse`, so acceptance is unchanged): a poll
/// with two options, one relay, polltype and endsAt
/// measured ~1.19 -> ~0.41 us, ten options and three
/// relays ~4.28 -> ~1.44 us and a response with a hinted
/// `e` ~2.11 -> ~0.24 us, AOT, alternating rounds
/// (external bench, which also sweeps old
/// against new over 141,764 cases with the same reasons).
String? invalidPollReason(Event event) {
  if (event.kind == 1068) return _pollReason(event);
  if (event.kind == 1018) return _responseReason(event);
  return null;
}

String? _pollReason(Event event) {
  if (_isBlank(event.content)) {
    return 'invalid: encuesta kind 1068 sin pregunta en content '
        '(NIP-88)';
  }
  // Options: the count rejection outranks a malformed or
  // repeated option, so the first failure is remembered
  // while the walk finishes counting.
  var optionCount = 0;
  String? optionFailure;
  final ids = <String>{};
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'option') continue;
    optionCount++;
    if (optionFailure != null) continue;
    if (t.length < 3 || !_isOptionId(t[1]) || t[2].isEmpty) {
      optionFailure =
          'invalid: tag option debe ser ["option", '
          '<id alfanumérico>, <etiqueta>] (NIP-88)';
    } else if (!ids.add(t[1])) {
      optionFailure =
          'invalid: id de opción repetido en la encuesta '
          '(NIP-88)';
    }
  }
  if (optionCount < 2) {
    return 'invalid: encuesta kind 1068 exige al menos dos tags '
        'option (NIP-88)';
  }
  if (optionFailure != null) return optionFailure;

  final relays = <String>{};
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'relay') continue;
    if (t.length < 2 || !isValidRelayUrl(t[1])) {
      return 'invalid: tag relay de la encuesta no es URL '
          'ws(s) (NIP-88)';
    }
    if (!relays.add(t[1])) {
      return 'invalid: tag relay repetido en la encuesta '
          '(NIP-88)';
    }
  }

  var typeCount = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'polltype') continue;
    typeCount++;
    // A second polltype and a malformed one share the
    // reason, so either rejects on the spot.
    if (typeCount > 1 ||
        t.length < 2 ||
        (t[1] != 'singlechoice' && t[1] != 'multiplechoice')) {
      return 'invalid: polltype debe ser singlechoice o '
          'multiplechoice, a lo sumo uno (NIP-88)';
    }
  }

  // endsAt: the count rejection outranks a malformed
  // first value, so count first, then judge the single.
  var endsCount = 0;
  List<String>? endsTag;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'endsAt') continue;
    endsCount++;
    endsTag ??= t;
  }
  if (endsCount > 1) {
    return 'invalid: más de un tag endsAt en la encuesta '
        '(NIP-88)';
  }
  if (endsTag != null) {
    final endsAt = endsTag.length >= 2 ? int.tryParse(endsTag[1]) : null;
    if (endsAt == null || endsAt <= event.createdAt) {
      return 'invalid: endsAt debe ser timestamp unix posterior '
          'al created_at de la encuesta (NIP-88)';
    }
  }
  return null;
}

String? _responseReason(Event event) {
  var eCount = 0;
  List<String>? single;
  for (final t in event.tags) {
    if (t.isNotEmpty && t[0] == 'e') {
      eCount++;
      single ??= t;
    }
  }
  if (eCount != 1 || single!.length < 2 || !isLowercaseHex(single[1], 64)) {
    return 'invalid: respuesta kind 1018 exige exactamente un '
        'tag e con el id hex64 de la encuesta (NIP-88)';
  }
  // Relay hint on the `e` tag (third position, NIP-10): when
  // present it must be a ws(s) URL.
  if (single.length >= 3 &&
      single[2].isNotEmpty &&
      !isValidRelayUrl(single[2])) {
    return 'invalid: relay hint del tag e de la respuesta no '
        'es ws(s) (NIP-88)';
  }
  var responses = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'response') continue;
    responses++;
    // A malformed response implies at least one exists,
    // so it rejects ahead of the empty check below.
    if (t.length < 2 || !_isOptionId(t[1])) {
      return 'invalid: tag response debe ser ["response", '
          '<id de opción alfanumérico>] (NIP-88)';
    }
  }
  if (responses == 0) {
    return 'invalid: respuesta kind 1018 sin tag response '
        '(NIP-88)';
  }
  return null;
}
