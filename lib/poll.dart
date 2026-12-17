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

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _optionId = RegExp(r'^[A-Za-z0-9]+$');

bool _isValidRelayUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Returns null when [event] is neither a poll nor a poll
/// response, or when it is well formed; otherwise returns
/// the rejection reason for the relay to send back.
String? invalidPollReason(Event event) {
  if (event.kind == 1068) return _pollReason(event);
  if (event.kind == 1018) return _responseReason(event);
  return null;
}

String? _pollReason(Event event) {
  if (event.content.trim().isEmpty) {
    return 'invalid: encuesta kind 1068 sin pregunta en content '
        '(NIP-88)';
  }
  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
      ];

  final options = tags('option');
  if (options.length < 2) {
    return 'invalid: encuesta kind 1068 exige al menos dos tags '
        'option (NIP-88)';
  }
  final ids = <String>{};
  for (final t in options) {
    if (t.length < 3 || !_optionId.hasMatch(t[1]) || t[2].isEmpty) {
      return 'invalid: tag option debe ser ["option", '
          '<id alfanumérico>, <etiqueta>] (NIP-88)';
    }
    if (!ids.add(t[1])) {
      return 'invalid: id de opción repetido en la encuesta '
          '(NIP-88)';
    }
  }

  final relays = <String>{};
  for (final t in tags('relay')) {
    if (t.length < 2 || !_isValidRelayUrl(t[1])) {
      return 'invalid: tag relay de la encuesta no es URL '
          'ws(s) (NIP-88)';
    }
    if (!relays.add(t[1])) {
      return 'invalid: tag relay repetido en la encuesta '
          '(NIP-88)';
    }
  }

  final types = tags('polltype');
  if (types.length > 1 ||
      (types.isNotEmpty &&
          (types.single.length < 2 ||
              !const {'singlechoice', 'multiplechoice'}
                  .contains(types.single[1])))) {
    return 'invalid: polltype debe ser singlechoice o '
        'multiplechoice, a lo sumo uno (NIP-88)';
  }

  final endsAtTags = tags('endsAt');
  if (endsAtTags.length > 1) {
    return 'invalid: más de un tag endsAt en la encuesta '
        '(NIP-88)';
  }
  if (endsAtTags.isNotEmpty) {
    final endsAt = endsAtTags.single.length >= 2
        ? int.tryParse(endsAtTags.single[1])
        : null;
    if (endsAt == null || endsAt <= event.createdAt) {
      return 'invalid: endsAt debe ser timestamp unix posterior '
          'al created_at de la encuesta (NIP-88)';
    }
  }
  return null;
}

String? _responseReason(Event event) {
  final es = [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == 'e') t
  ];
  if (es.length != 1 ||
      es.single.length < 2 ||
      !_hex64.hasMatch(es.single[1])) {
    return 'invalid: respuesta kind 1018 exige exactamente un '
        'tag e con el id hex64 de la encuesta (NIP-88)';
  }
  // Relay hint on the `e` tag (third position, NIP-10): when
  // present it must be a ws(s) URL.
  final e = es.single;
  if (e.length >= 3 && e[2].isNotEmpty && !_isValidRelayUrl(e[2])) {
    return 'invalid: relay hint del tag e de la respuesta no '
        'es ws(s) (NIP-88)';
  }

  final responses = [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == 'response') t
  ];
  if (responses.isEmpty) {
    return 'invalid: respuesta kind 1018 sin tag response '
        '(NIP-88)';
  }
  for (final t in responses) {
    if (t.length < 2 || !_optionId.hasMatch(t[1])) {
      return 'invalid: tag response debe ser ["response", '
          '<id de opción alfanumérico>] (NIP-88)';
    }
  }
  return null;
}
