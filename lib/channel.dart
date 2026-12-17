/// NIP-28 public chat, relay side: channel creation kind 40
/// and metadata kind 41 (content is JSON with `name`/
/// `about`/`picture`; kind 41 carries an `e` tag to the
/// creation event), message kind 42 (`e` tag to the channel
/// with a `root` marker and, when replying to another
/// message, a second `e` with a `reply` marker), hide
/// message kind 43 (`e` tag to the message) and mute user
/// kind 44 (`p` tag); in 43/44 the content is JSON with an
/// optional `reason`.
///
/// The relay validates the shape and stores/forwards; it
/// does not decide who may rename the channel or whose
/// hide/mute requests to honor (channel creator, message
/// author): that belongs to the client, which is the one
/// that knows the whole channel. Nor does it require the
/// referenced channel/message to exist on this relay: it
/// may arrive through another one and the reference must
/// keep working for `#e`/`#p` filters.
library;

import 'event.dart';
import 'limits.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

bool _isValidRelayUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

List<List<String>> _tags(Event event, String name) => [
      for (final t in event.tags)
        if (t.isNotEmpty && t[0] == name) t
    ];

/// Relay hint of an e/p tag (position 3): empty or ws(s).
bool _isValidHint(List<String> tag) =>
    tag.length < 3 || tag[2].isEmpty || _isValidRelayUrl(tag[2]);

/// Channel JSON object content (40/41): non-empty `name`,
/// `about`/`picture` strings when present, picture http(s)
/// when not empty. Extra keys are tolerated (future
/// compatibility).
String? _metadataReason(Event event) {
  Object? decoded;
  try {
    decoded = boundedJsonDecode(event.content);
  } on FormatException {
    return 'invalid: content del canal kind ${event.kind} no '
        'es JSON (NIP-28)';
  }
  if (decoded is! Map) {
    return 'invalid: content del canal kind ${event.kind} debe '
        'ser un objeto JSON (NIP-28)';
  }
  final name = decoded['name'];
  if (name is! String || name.trim().isEmpty) {
    return 'invalid: canal kind ${event.kind} sin name no '
        'vacío en el JSON (NIP-28)';
  }
  final about = decoded['about'];
  if (about != null && about is! String) {
    return 'invalid: about del canal kind ${event.kind} debe '
        'ser string (NIP-28)';
  }
  final picture = decoded['picture'];
  if (picture != null && picture is! String) {
    return 'invalid: picture del canal kind ${event.kind} debe '
        'ser string (NIP-28)';
  }
  if (picture is String && picture.isNotEmpty) {
    final uri = Uri.tryParse(picture);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return 'invalid: picture del canal kind ${event.kind} no '
          'es URL http(s) (NIP-28)';
    }
  }
  return null;
}

/// Content of 43/44: empty or a JSON object with a string
/// `reason`.
String? _reasonContentReason(Event event) {
  if (event.content.trim().isEmpty) return null;
  Object? decoded;
  try {
    decoded = boundedJsonDecode(event.content);
  } on FormatException {
    return 'invalid: content kind ${event.kind} no es JSON '
        '(NIP-28)';
  }
  if (decoded is! Map) {
    return 'invalid: content kind ${event.kind} debe ser un '
        'objeto JSON (NIP-28)';
  }
  final reason = decoded['reason'];
  if (reason != null && reason is! String) {
    return 'invalid: reason kind ${event.kind} debe ser string '
        '(NIP-28)';
  }
  return null;
}

/// Exactly one hex64 `e` tag with a valid hint (41 and 43).
String? _singleEReason(Event event, String target) {
  final eTags = _tags(event, 'e');
  if (eTags.length != 1 ||
      eTags.single.length < 2 ||
      !_hex64.hasMatch(eTags.single[1])) {
    return 'invalid: kind ${event.kind} exige exactamente un '
        'tag e con el id hex64 $target (NIP-28)';
  }
  if (!_isValidHint(eTags.single)) {
    return 'invalid: relay hint del tag e kind ${event.kind} '
        'no es ws(s) (NIP-28)';
  }
  return null;
}

/// Kind 42 message: non-empty content, one `root` `e` to
/// the channel, at most one `reply` `e` to another message,
/// hex64 `p` tags.
String? _messageReason(Event event) {
  if (event.content.trim().isEmpty) {
    return 'invalid: mensaje de canal kind 42 sin content '
        '(NIP-28)';
  }
  final eTags = _tags(event, 'e');
  final roots = [
    for (final t in eTags)
      if (t.length >= 4 && t[3] == 'root') t
  ];
  final replies = [
    for (final t in eTags)
      if (t.length >= 4 && t[3] == 'reply') t
  ];
  if (roots.length != 1 ||
      replies.length > 1 ||
      eTags.length != roots.length + replies.length) {
    return 'invalid: mensaje kind 42 exige un tag e root al '
        'canal y a lo sumo un e reply (NIP-28)';
  }
  for (final t in eTags) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag e del mensaje kind 42 no es id '
          'hex64 (NIP-28)';
    }
    if (!_isValidHint(t)) {
      return 'invalid: relay hint del tag e kind 42 no es '
          'ws(s) (NIP-28)';
    }
  }
  if (replies.isNotEmpty && replies.single[1] == roots.single[1]) {
    return 'invalid: el e reply del mensaje kind 42 no puede '
        'ser el canal (NIP-28)';
  }
  for (final t in _tags(event, 'p')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1]) || !_isValidHint(t)) {
      return 'invalid: tag p del mensaje kind 42 no es pubkey '
          'hex64 con hint ws(s) (NIP-28)';
    }
  }
  return null;
}

/// Returns why [event] is not a well-formed NIP-28 channel
/// event, as an `invalid: ...` reason ready to send back to
/// the client, or null when the event is well formed or is
/// not a channel kind (40-44) at all.
String? invalidChannelReason(Event event) {
  switch (event.kind) {
    case 40:
      return _metadataReason(event);
    case 41:
      return _metadataReason(event) ??
          _singleEReason(event, 'de la creación del canal');
    case 42:
      return _messageReason(event);
    case 43:
      return _singleEReason(event, 'del mensaje a ocultar') ??
          _reasonContentReason(event);
    case 44:
      final pTags = _tags(event, 'p');
      if (pTags.length != 1 ||
          pTags.single.length < 2 ||
          !_hex64.hasMatch(pTags.single[1]) ||
          !_isValidHint(pTags.single)) {
        return 'invalid: kind 44 exige exactamente un tag p con '
            'la pubkey hex64 a silenciar (NIP-28)';
      }
      return _reasonContentReason(event);
    default:
      return null;
  }
}
