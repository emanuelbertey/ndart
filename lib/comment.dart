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

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
final _numericKind = RegExp(r'^(0|[1-9]\d*)$');
final _externalType = RegExp(r'^[A-Za-z0-9][A-Za-z0-9:._/-]*$');

/// A validated scope (root or parent), used to cross-check both.
class _Scope {
  _Scope(this.letter, this.value, this.kind);
  final String letter; // E/A/I or e/a/i, as it arrived
  final String value;
  final String kind; // the K or k value

  /// Same object as another scope, ignoring letter case.
  bool isSameObject(_Scope other) =>
      letter.toLowerCase() == other.letter.toLowerCase() &&
      value == other.value &&
      kind == other.kind;
}

/// Validates one level (root when [isRoot], parent otherwise).
/// Returns the scope, or the rejection reason in the record.
({_Scope? scope, String? reason}) _level(Event event, {required bool isRoot}) {
  final letters = isRoot ? const ['E', 'A', 'I'] : const ['e', 'a', 'i'];
  final kindLetter = isRoot ? 'K' : 'k';
  final authorLetter = isRoot ? 'P' : 'p';
  final name = isRoot ? 'raíz' : 'padre';
  final ofTheName = isRoot ? 'de la raíz' : 'del padre';
  List<List<String>> tags(String n) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == n) t
      ];

  final scopes = [for (final l in letters) ...tags(l)];
  if (scopes.length != 1) {
    return (
      scope: null,
      reason: 'invalid: comentario kind 1111 debe tener exactamente '
          'un ámbito $name (${letters.join('/')}), tiene '
          '${scopes.length} (NIP-22)'
    );
  }
  final scope = scopes.single;
  final letter = scope[0];
  if (scope.length < 2 || scope[1].isEmpty) {
    return (
      scope: null,
      reason: 'invalid: tag $letter de comentario sin valor (NIP-22)'
    );
  }
  final value = scope[1];

  final kinds = tags(kindLetter);
  if (kinds.length != 1 || kinds.single.length < 2) {
    return (
      scope: null,
      reason: 'invalid: comentario kind 1111 debe tener exactamente '
          'un tag $kindLetter con el kind/tipo $ofTheName (NIP-22)'
    );
  }
  final kind = kinds.single[1];

  final authors = tags(authorLetter);
  for (final t in authors) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return (
        scope: null,
        reason: 'invalid: tag $authorLetter de comentario no es '
            'pubkey hex64 (NIP-22)'
      );
    }
  }
  final authorPubkeys = [for (final t in authors) t[1]];

  if (letter.toLowerCase() == 'i') {
    // External scope (NIP-73): K/k is the type (web,
    // podcast:guid...), not a numeric kind; there is no Nostr
    // author to point at.
    if (_numericKind.hasMatch(kind) || !_externalType.hasMatch(kind)) {
      return (
        scope: null,
        reason: 'invalid: tag $kindLetter de comentario externo debe '
            'ser el tipo NIP-73 (p. ej. web), no "$kind" (NIP-22)'
      );
    }
    return (scope: _Scope(letter, value, kind), reason: null);
  }

  // Nostr scope (event or coordinate): numeric K/k, never kind 1.
  if (!_numericKind.hasMatch(kind) || int.parse(kind) > 65535) {
    return (
      scope: null,
      reason: 'invalid: tag $kindLetter de comentario no es kind '
          'numérico (NIP-22)'
    );
  }
  if (kind == '1') {
    return (
      scope: null,
      reason: 'invalid: comentario kind 1111 no puede responder a '
          'una nota kind 1, para eso NIP-10 (NIP-22)'
    );
  }
  if (authorPubkeys.isEmpty) {
    return (
      scope: null,
      reason: 'invalid: comentario kind 1111 sin tag $authorLetter '
          'con el autor $ofTheName (NIP-22)'
    );
  }

  if (letter.toLowerCase() == 'e') {
    if (!_hex64.hasMatch(value)) {
      return (
        scope: null,
        reason: 'invalid: tag $letter de comentario no es id '
            'hex64 (NIP-22)'
      );
    }
    // Pubkey hint (4th element): when present it is the author
    // and must be among the declared P/p tags.
    if (scope.length >= 4 && scope[3].isNotEmpty) {
      if (!_hex64.hasMatch(scope[3])) {
        return (
          scope: null,
          reason: 'invalid: pubkey hint del tag $letter no es '
              'hex64 (NIP-22)'
        );
      }
      if (!authorPubkeys.contains(scope[3])) {
        return (
          scope: null,
          reason: 'invalid: pubkey hint del tag $letter no coincide '
              'con ningún tag $authorLetter (NIP-22)'
        );
      }
    }
  } else {
    final coord = _coordinate.firstMatch(value);
    if (coord == null) {
      return (
        scope: null,
        reason: 'invalid: tag $letter de comentario no es coordenada '
            'kind:pubkey:d (NIP-22)'
      );
    }
    if (coord.group(1) != kind) {
      return (
        scope: null,
        reason: 'invalid: tag $kindLetter "$kind" no coincide con '
            'el kind de la coordenada $letter (NIP-22)'
      );
    }
    if (!authorPubkeys.contains(coord.group(2))) {
      return (
        scope: null,
        reason: 'invalid: tag $authorLetter no es el autor de la '
            'coordenada $letter (NIP-22)'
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
  if (event.content.trim().isEmpty) {
    return 'invalid: comentario kind 1111 sin contenido (NIP-22)';
  }
  final root = _level(event, isRoot: true);
  if (root.reason != null) return root.reason;
  final parent = _level(event, isRoot: false);
  if (parent.reason != null) return parent.reason;

  // Root/parent consistency: either top level (parent = root)
  // or the parent is another comment. A different parent that is
  // not kind 1111 would hang the thread off two objects at once.
  if (!root.scope!.isSameObject(parent.scope!) &&
      parent.scope!.kind != '1111') {
    return 'invalid: comentario kind 1111 con padre distinto de la '
        'raíz que no es otro comentario k=1111 (NIP-22)';
  }
  return null;
}
