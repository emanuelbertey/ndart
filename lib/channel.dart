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
import 'hex.dart';
import 'limits.dart';
import 'relay_url.dart';

/// Whether [value] is empty after `trim`, scanned without
/// copying it. The character set is exactly Dart's `trim`
/// set, swept against `trim().isEmpty` over the whole BMP
/// (.tmp/bench_channel1743.dart). Scanning stops at the
/// first non-whitespace character, so ordinary content
/// costs one look.
bool _isBlank(String value) {
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final space = c == 0x20 ||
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

/// Relay hint of an e/p tag (position 3): empty or ws(s).
/// The shared [isValidRelayUrl] scan accepts the common
/// shape in place and falls back to `Uri.tryParse`
/// outside it, so acceptance is unchanged.
bool _isValidHint(List<String> tag) =>
    tag.length < 3 || tag[2].isEmpty || isValidRelayUrl(tag[2]);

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
  if (name is! String || _isBlank(name)) {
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
  if (_isBlank(event.content)) return null;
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
/// The tag list is walked in place counting matches and
/// remembering the first, instead of building a fresh list
/// per lookup, and the id is scanned with [isLowercaseHex]
/// instead of a hex64 RegExp: a kind 43 with one hinted
/// `e` measured ~1.76 -> ~0.20 us, AOT, alternating rounds
/// (.tmp/bench_channel1743.dart, which also sweeps old
/// against new over 193,996 cases with the same reasons).
String? _singleEReason(Event event, String target) {
  var count = 0;
  List<String>? single;
  for (final t in event.tags) {
    if (t.isNotEmpty && t[0] == 'e') {
      count++;
      single ??= t;
    }
  }
  if (count != 1 || single!.length < 2 || !isLowercaseHex(single[1], 64)) {
    return 'invalid: kind ${event.kind} exige exactamente un '
        'tag e con el id hex64 $target (NIP-28)';
  }
  if (!_isValidHint(single)) {
    return 'invalid: relay hint del tag e kind ${event.kind} '
        'no es ws(s) (NIP-28)';
  }
  return null;
}

/// Kind 42 message: non-empty content, one `root` `e` to
/// the channel, at most one `reply` `e` to another message,
/// hex64 `p` tags. Counts and the root/reply tags are
/// collected walking the tag list in place (the old code
/// built four lists: `e` tags, roots, replies, `p` tags)
/// and ids are scanned instead of RegExp-matched, keeping
/// the same rejection precedence: structure first, then
/// each `e` id/hint in tag order, then reply-is-channel,
/// then the `p` tags. Root+reply+one `p`, all hinted,
/// measured ~5.58 -> ~0.76 us and root plus ten hinted
/// `p` tags ~19.7 -> ~2.2 us, AOT, alternating rounds
/// (.tmp/bench_channel1743.dart).
String? _messageReason(Event event) {
  if (_isBlank(event.content)) {
    return 'invalid: mensaje de canal kind 42 sin content '
        '(NIP-28)';
  }
  var eCount = 0;
  var rootCount = 0;
  var replyCount = 0;
  List<String>? root;
  List<String>? reply;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'e') continue;
    eCount++;
    if (t.length >= 4 && t[3] == 'root') {
      rootCount++;
      root ??= t;
    } else if (t.length >= 4 && t[3] == 'reply') {
      replyCount++;
      reply ??= t;
    }
  }
  if (rootCount != 1 || replyCount > 1 || eCount != rootCount + replyCount) {
    return 'invalid: mensaje kind 42 exige un tag e root al '
        'canal y a lo sumo un e reply (NIP-28)';
  }
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'e') continue;
    if (t.length < 2 || !isLowercaseHex(t[1], 64)) {
      return 'invalid: tag e del mensaje kind 42 no es id '
          'hex64 (NIP-28)';
    }
    if (!_isValidHint(t)) {
      return 'invalid: relay hint del tag e kind 42 no es '
          'ws(s) (NIP-28)';
    }
  }
  if (reply != null && reply[1] == root![1]) {
    return 'invalid: el e reply del mensaje kind 42 no puede '
        'ser el canal (NIP-28)';
  }
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'p') continue;
    if (t.length < 2 || !isLowercaseHex(t[1], 64) || !_isValidHint(t)) {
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
      var count = 0;
      List<String>? single;
      for (final t in event.tags) {
        if (t.isNotEmpty && t[0] == 'p') {
          count++;
          single ??= t;
        }
      }
      if (count != 1 ||
          single!.length < 2 ||
          !isLowercaseHex(single[1], 64) ||
          !_isValidHint(single)) {
        return 'invalid: kind 44 exige exactamente un tag p con '
            'la pubkey hex64 a silenciar (NIP-28)';
      }
      return _reasonContentReason(event);
    default:
      return null;
  }
}
