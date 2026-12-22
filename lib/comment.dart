/// NIP-22 comments, relay side: kind 1111 is a threaded note
/// always scoped to a root. The root goes in uppercase (`E` for
/// an event, `A` for an addressable coordinate or `I` for an
/// external NIP-73 identifier, with `K` = the root's kind/type
/// and `P` = its author when there is one) and the direct parent
/// in lowercase (`e`/`a`/`i`, with `k` and `p`). In a top-level
/// comment root and parent are the same object; in a reply the
/// parent is another comment (`k` = 1111) and the root stays the
/// commented object. That way a client asks for the whole thread
/// by `#A`/`#E`/`#I` and for direct replies by `#e`.
///
/// The relay validates the shape: non-empty content, exactly one
/// root scope and one parent scope, `K`/`k` present and
/// consistent with the scope (numeric kind for event/coordinate,
/// external type for `I`/`i`, and for a coordinate the kind and
/// author taken from the coordinate itself), `P`/`p` hex64 when
/// the scope is a Nostr event, and never commenting on a kind 1
/// note (the spec forbids it: that is what NIP-10 is for). Valid
/// comments are stored/broadcast and filtered by the single-letter
/// tags, uppercase included (`#A`, `#E`, `#I`, `#K`, `#P`).
library;

import 'event.dart';
import 'hex.dart';

/// Whether [value] is all whitespace, with exactly the set
/// `String.trim` removes (Unicode White_Space plus the BOM),
/// swept over the whole BMP against `trim` in the bench.
/// Scanning stops at the first non-whitespace character, so
/// ordinary content costs one look instead of the trimmed
/// copy `content.trim().isEmpty` used to allocate.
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

/// Whether [value] is a numeric kind with no leading zero
/// (`^(0|[1-9]\d*)$`, the RegExp this replaces; `\d` is
/// ASCII-only in Dart RegExps).
bool _isNumericKind(String value) {
  if (value.isEmpty) return false;
  final first = value.codeUnitAt(0);
  if (first == 0x30) return value.length == 1; // "0"
  if (first < 0x31 || first > 0x39) return false;
  for (var i = 1; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return false;
  }
  return true;
}

/// Whether [value] is a NIP-73 external type
/// (`^[A-Za-z0-9][A-Za-z0-9:._/-]*$`, the RegExp this
/// replaces).
bool _isExternalType(String value) {
  if (value.isEmpty) return false;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final alnum =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a);
    if (alnum) continue;
    if (i == 0) return false;
    if (c != 0x3a && // :
        c != 0x2e && // .
        c != 0x5f && // _
        c != 0x2f && // /
        c != 0x2d) {
      // -
      return false;
    }
  }
  return true;
}

/// A validated scope (root or parent), used to cross-check both.
class _Scope {
  _Scope(this.letter, this.value, this.kind);
  final String letter; // E/A/I or e/a/i, as it arrived
  final String value;
  final String kind; // the K or k value

  /// Same object as another scope, ignoring letter case.
  bool isSameObject(_Scope other) {
    int lower(String s) {
      final c = s.codeUnitAt(0);
      return c >= 0x41 && c <= 0x5a ? c + 0x20 : c;
    }

    return lower(letter) == lower(other.letter) &&
        value == other.value &&
        kind == other.kind;
  }
}

/// What one pass over the tags collected for one level (root
/// or parent): the scope and kind tags with their counts
/// (only the first is kept; more than one is a rejection
/// whatever they carry) and the author pubkeys, with a flag
/// for a malformed author tag. The old version filtered the
/// whole tag list once per letter per level (ten passes with
/// ten fresh lists) and checked hex64, the coordinate, the
/// numeric kind and the external type with RegExps; a
/// top-level comment paid ~12 us for that, against ~1 us for
/// this single pass with hand scans, AOT, alternating rounds
/// (external bench, which also sweeps old vs
/// new over tens of thousands of cases). Rejection
/// precedence and reasons are unchanged: collection has no
/// observable effect, and the root is still judged in full
/// before the parent.
class _Level {
  int scopeCount = 0;
  List<String>? scope;
  int kindCount = 0;
  List<String>? kindTag;
  List<String>? authors;
  bool authorBad = false;
}

/// Validates one level (root when [isRoot], parent otherwise)
/// from what the single pass collected. Returns the scope, or
/// the rejection reason in the record.
({_Scope? scope, String? reason}) _judge(_Level level, {required bool isRoot}) {
  final letters = isRoot ? 'E/A/I' : 'e/a/i';
  final kindLetter = isRoot ? 'K' : 'k';
  final authorLetter = isRoot ? 'P' : 'p';
  final name = isRoot ? 'raíz' : 'padre';
  final ofTheName = isRoot ? 'de la raíz' : 'del padre';

  if (level.scopeCount != 1) {
    return (
      scope: null,
      reason:
          'invalid: comentario kind 1111 debe tener exactamente '
          'un ámbito $name ($letters), tiene '
          '${level.scopeCount} (NIP-22)',
    );
  }
  final scope = level.scope!;
  final letter = scope[0];
  if (scope.length < 2 || scope[1].isEmpty) {
    return (
      scope: null,
      reason: 'invalid: tag $letter de comentario sin valor (NIP-22)',
    );
  }
  final value = scope[1];

  if (level.kindCount != 1 || level.kindTag!.length < 2) {
    return (
      scope: null,
      reason:
          'invalid: comentario kind 1111 debe tener exactamente '
          'un tag $kindLetter con el kind/tipo $ofTheName (NIP-22)',
    );
  }
  final kind = level.kindTag![1];

  if (level.authorBad) {
    return (
      scope: null,
      reason:
          'invalid: tag $authorLetter de comentario no es '
          'pubkey hex64 (NIP-22)',
    );
  }
  final authorPubkeys = level.authors ?? const <String>[];

  if (letter == 'I' || letter == 'i') {
    // External scope (NIP-73): K/k is the type (web,
    // podcast:guid...), not a numeric kind; there is no Nostr
    // author to point at.
    if (_isNumericKind(kind) || !_isExternalType(kind)) {
      return (
        scope: null,
        reason:
            'invalid: tag $kindLetter de comentario externo debe '
            'ser el tipo NIP-73 (p. ej. web), no "$kind" (NIP-22)',
      );
    }
    return (scope: _Scope(letter, value, kind), reason: null);
  }

  // Nostr scope (event or coordinate): numeric K/k, never kind 1.
  // No leading zeros, so more than five digits is over 65535
  // without parsing; at 19+ digits the old int.parse could
  // overflow, and it still runs there so the same
  // FormatException propagates.
  if (!_isNumericKind(kind) ||
      kind.length > 5 ||
      (kind.length == 5 && kind.compareTo('65535') > 0)) {
    if (kind.length >= 19 && _isNumericKind(kind)) int.parse(kind);
    return (
      scope: null,
      reason:
          'invalid: tag $kindLetter de comentario no es kind '
          'numérico (NIP-22)',
    );
  }
  if (kind == '1') {
    return (
      scope: null,
      reason:
          'invalid: comentario kind 1111 no puede responder a '
          'una nota kind 1, para eso NIP-10 (NIP-22)',
    );
  }
  if (authorPubkeys.isEmpty) {
    return (
      scope: null,
      reason:
          'invalid: comentario kind 1111 sin tag $authorLetter '
          'con el autor $ofTheName (NIP-22)',
    );
  }

  if (letter == 'E' || letter == 'e') {
    if (!isLowercaseHex(value, 64)) {
      return (
        scope: null,
        reason:
            'invalid: tag $letter de comentario no es id '
            'hex64 (NIP-22)',
      );
    }
    // Pubkey hint (4th element): when present it is the author
    // and must be among the declared P/p tags.
    if (scope.length >= 4 && scope[3].isNotEmpty) {
      if (!isLowercaseHex(scope[3], 64)) {
        return (
          scope: null,
          reason:
              'invalid: pubkey hint del tag $letter no es '
              'hex64 (NIP-22)',
        );
      }
      if (!authorPubkeys.contains(scope[3])) {
        return (
          scope: null,
          reason:
              'invalid: pubkey hint del tag $letter no coincide '
              'con ningún tag $authorLetter (NIP-22)',
        );
      }
    }
  } else {
    // Coordinate kind:pubkey:d, scanned in place
    // (`^(\d+):([0-9a-f]{64}):(.*)$` with dotAll, the RegExp
    // this replaces: the d part is the rest, colons and
    // newlines included, possibly empty).
    var i = 0;
    while (i < value.length) {
      final c = value.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) break;
      i++;
    }
    var wellFormed = i > 0 && i + 66 <= value.length && value[i] == ':';
    if (wellFormed) {
      for (var j = i + 1; j < i + 65; j++) {
        final c = value.codeUnitAt(j);
        if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
          wellFormed = false;
          break;
        }
      }
      if (wellFormed && value[i + 65] != ':') wellFormed = false;
    }
    if (!wellFormed) {
      return (
        scope: null,
        reason:
            'invalid: tag $letter de comentario no es coordenada '
            'kind:pubkey:d (NIP-22)',
      );
    }
    if (kind.length != i || !value.startsWith(kind)) {
      return (
        scope: null,
        reason:
            'invalid: tag $kindLetter "$kind" no coincide con '
            'el kind de la coordenada $letter (NIP-22)',
      );
    }
    var authorMatches = false;
    for (final author in authorPubkeys) {
      if (value.startsWith(author, i + 1)) {
        authorMatches = true;
        break;
      }
    }
    if (!authorMatches) {
      return (
        scope: null,
        reason:
            'invalid: tag $authorLetter no es el autor de la '
            'coordenada $letter (NIP-22)',
      );
    }
  }
  return (scope: _Scope(letter, value, kind), reason: null);
}

/// Returns null when [event] is not a kind 1111 comment or is a
/// well-formed one; otherwise returns the rejection reason. A
/// valid comment has non-empty content, exactly one root scope
/// (`E`/`A`/`I` with `K`, plus `P` for Nostr scopes) and one
/// parent scope (`e`/`a`/`i` with `k`, plus `p`); the parent is
/// either the root itself (top level) or another comment
/// (`k` = 1111), and the root is never a kind 1 note.
String? invalidCommentReason(Event event) {
  if (event.kind != 1111) return null;
  if (_isBlank(event.content)) {
    return 'invalid: comentario kind 1111 sin contenido (NIP-22)';
  }
  final root = _Level();
  final parent = _Level();
  for (final t in event.tags) {
    if (t.isEmpty) continue;
    switch (t[0]) {
      case 'E':
      case 'A':
      case 'I':
        root.scopeCount++;
        root.scope ??= t;
      case 'e':
      case 'a':
      case 'i':
        parent.scopeCount++;
        parent.scope ??= t;
      case 'K':
        root.kindCount++;
        root.kindTag ??= t;
      case 'k':
        parent.kindCount++;
        parent.kindTag ??= t;
      case 'P':
        if (t.length < 2 || !isLowercaseHex(t[1], 64)) {
          root.authorBad = true;
        } else {
          (root.authors ??= []).add(t[1]);
        }
      case 'p':
        if (t.length < 2 || !isLowercaseHex(t[1], 64)) {
          parent.authorBad = true;
        } else {
          (parent.authors ??= []).add(t[1]);
        }
    }
  }
  final rootJudged = _judge(root, isRoot: true);
  if (rootJudged.reason != null) return rootJudged.reason;
  final parentJudged = _judge(parent, isRoot: false);
  if (parentJudged.reason != null) return parentJudged.reason;

  // Root/parent consistency: either top level (parent = root)
  // or the parent is another comment. A different parent that is
  // not kind 1111 would hang the thread off two objects at once.
  if (!rootJudged.scope!.isSameObject(parentJudged.scope!) &&
      parentJudged.scope!.kind != '1111') {
    return 'invalid: comentario kind 1111 con padre distinto de la '
        'raíz que no es otro comentario k=1111 (NIP-22)';
  }
  return null;
}
