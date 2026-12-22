/// NIP-A0 voice messages, relay side: kind 1222 is the root
/// message and kind 1244 the reply, meant for short audio
/// (the spec suggests up to 60 s, a SHOULD for the publishing
/// client; the relay neither downloads the audio nor measures
/// its duration).
///
/// Spec shape: `content` MUST be a direct URL to the audio
/// file (http/https, no text around it); the SHOULD format is
/// `audio/mp4` (.m4a AAC/Opus) and clients MAY accept
/// ogg/webm/mpeg, so no specific extension or MIME type is
/// required. The `imeta` tag (NIP-92) is optional preview
/// data (`waveform`/`duration`, whose shape imeta.dart already
/// validates); when present, its `url` must be the content
/// URL — it previews that audio, not another one — and its
/// `m`, when present, must be an audio type.
///
/// A 1244 reply MUST follow the NIP-22 structure: root in
/// uppercase (`E`/`A`/`I` with `K` and `P`) and direct parent
/// in lowercase (`e`/`a`/`i` with `k` and `p`). At the top
/// level root and parent are the same message; in a nested
/// reply the parent is another voice message (1222/1244) or a
/// 1111 comment in the thread. That way the thread is queried
/// by `#E`/`#A`/`#I` and direct replies by `#e`. Tags from
/// other NIPs (`t`, `g`, ...) pass as on any kind. An invalid
/// shape is rejected and not stored.
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _numericKind = RegExp(r'^(0|[1-9]\d*)$');
final _externalType = RegExp(r'^[A-Za-z0-9][A-Za-z0-9:._/-]*$');

bool _urlAudio(String value) {
  if (value.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// One already-validated scope (root or parent), to cross-check them.
class _Scope {
  _Scope(this.letter, this.value, this.kind);
  final String letter;
  final String value;
  final String kind;

  bool sameObject(_Scope other) =>
      letter.toLowerCase() == other.letter.toLowerCase() &&
      value == other.value &&
      kind == other.kind;
}

/// Validates one NIP-22 level of a 1244 reply.
({_Scope? scope, String? reason}) _level(Event event, {required bool root}) {
  final letters = root ? const ['E', 'A', 'I'] : const ['e', 'a', 'i'];
  final kindLetter = root ? 'K' : 'k';
  final authorLetter = root ? 'P' : 'p';
  final name = root ? 'raíz' : 'padre';
  final ofName = root ? 'de la raíz' : 'del padre';
  List<List<String>> tags(String n) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == n) t,
  ];

  final scopes = [for (final l in letters) ...tags(l)];
  if (scopes.length != 1) {
    return (
      scope: null,
      reason:
          'invalid: respuesta de voz kind 1244 debe tener '
          'exactamente un ámbito $name (${letters.join('/')}), '
          'tiene ${scopes.length} (NIP-A0/NIP-22)',
    );
  }
  final scope = scopes.single;
  final letter = scope[0];
  if (scope.length < 2 || scope[1].isEmpty) {
    return (
      scope: null,
      reason:
          'invalid: tag $letter de respuesta de voz sin valor '
          '(NIP-A0/NIP-22)',
    );
  }
  final value = scope[1];

  final kinds = tags(kindLetter);
  if (kinds.length != 1 || kinds.single.length < 2) {
    return (
      scope: null,
      reason:
          'invalid: respuesta de voz kind 1244 debe tener '
          'exactamente un tag $kindLetter con el kind/tipo '
          '$ofName (NIP-A0/NIP-22)',
    );
  }
  final kind = kinds.single[1];

  final authors = tags(authorLetter);
  for (final t in authors) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return (
        scope: null,
        reason:
            'invalid: tag $authorLetter de respuesta de voz no '
            'es pubkey hex64 (NIP-A0/NIP-22)',
      );
    }
  }
  final pubs = [for (final t in authors) t[1]];

  if (letter.toLowerCase() == 'i') {
    // External scope (NIP-73): K/k is the type, not a kind.
    if (_numericKind.hasMatch(kind) || !_externalType.hasMatch(kind)) {
      return (
        scope: null,
        reason:
            'invalid: tag $kindLetter de respuesta de voz '
            'externa debe ser el tipo NIP-73 (p. ej. web), no '
            '"$kind" (NIP-A0/NIP-22)',
      );
    }
    return (scope: _Scope(letter, value, kind), reason: null);
  }

  if (!_numericKind.hasMatch(kind) || int.parse(kind) > 65535) {
    return (
      scope: null,
      reason:
          'invalid: tag $kindLetter de respuesta de voz no es '
          'kind numérico (NIP-A0/NIP-22)',
    );
  }
  if (pubs.isEmpty) {
    return (
      scope: null,
      reason:
          'invalid: respuesta de voz kind 1244 sin tag '
          '$authorLetter con el autor $ofName (NIP-A0/NIP-22)',
    );
  }

  if (letter.toLowerCase() == 'e') {
    if (!_hex64.hasMatch(value)) {
      return (
        scope: null,
        reason:
            'invalid: tag $letter de respuesta de voz no es '
            'id hex64 (NIP-A0/NIP-22)',
      );
    }
    if (scope.length >= 4 && scope[3].isNotEmpty) {
      if (!_hex64.hasMatch(scope[3])) {
        return (
          scope: null,
          reason:
              'invalid: pubkey hint del tag $letter no es '
              'hex64 (NIP-A0/NIP-22)',
        );
      }
      if (!pubs.contains(scope[3])) {
        return (
          scope: null,
          reason:
              'invalid: pubkey hint del tag $letter no coincide '
              'con ningún tag $authorLetter (NIP-A0/NIP-22)',
        );
      }
    }
  } else {
    final coord = _coordinate.firstMatch(value);
    if (coord == null) {
      return (
        scope: null,
        reason:
            'invalid: tag $letter de respuesta de voz no es '
            'coordenada kind:pubkey:d (NIP-A0/NIP-22)',
      );
    }
    if (coord.group(1) != kind) {
      return (
        scope: null,
        reason:
            'invalid: tag $kindLetter "$kind" no coincide con '
            'el kind de la coordenada $letter (NIP-A0/NIP-22)',
      );
    }
    if (!pubs.contains(coord.group(2))) {
      return (
        scope: null,
        reason:
            'invalid: tag $authorLetter no es el autor de la '
            'coordenada $letter (NIP-A0/NIP-22)',
      );
    }
  }
  return (scope: _Scope(letter, value, kind), reason: null);
}

/// Returns null when [event] is not a voice message or is
/// well formed; otherwise the rejection reason for the
/// kind 1222/1244 event.
String? invalidVoiceReason(Event event) {
  if (event.kind != 1222 && event.kind != 1244) return null;
  if (!_urlAudio(event.content)) {
    return 'invalid: mensaje de voz kind ${event.kind} debe '
        'tener por content la URL http(s) directa al audio '
        '(NIP-A0)';
  }
  // Optional imeta (shape already validated by imeta.dart): it
  // previews this audio, so same url and an audio m.
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'imeta') continue;
    for (final entry in t.skip(1)) {
      final cut = entry.indexOf(' ');
      // shape: imeta.dart judges it
      if (cut <= 0) continue;
      final key = entry.substring(0, cut);
      final value = entry.substring(cut + 1);
      if (key == 'url' && value != event.content) {
        return 'invalid: imeta de mensaje de voz con url distinta '
            'del content (NIP-A0)';
      }
      if (key == 'm' && !value.startsWith('audio/')) {
        return 'invalid: imeta de mensaje de voz con m no de '
            'audio: $value (NIP-A0)';
      }
    }
  }
  if (event.kind == 1222) return null;

  // 1244: full NIP-22 structure.
  final root = _level(event, root: true);
  if (root.reason != null) return root.reason;
  final parent = _level(event, root: false);
  if (parent.reason != null) return parent.reason;
  if (!root.scope!.sameObject(parent.scope!) &&
      !const {'1222', '1244', '1111'}.contains(parent.scope!.kind)) {
    return 'invalid: respuesta de voz kind 1244 con padre '
        'distinto de la raíz que no es otra voz ni comentario '
        'k=1222/1244/1111 (NIP-A0/NIP-22)';
  }
  return null;
}
