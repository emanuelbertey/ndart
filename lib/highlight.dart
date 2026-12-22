/// NIP-84 highlights, relay side: kind 9802 with the
/// highlighted portion in `content` (it may be empty when
/// what is highlighted is non-text media, e.g. NIP-94
/// audio/video). The source is tagged with `a`/`e` (a Nostr
/// event), `i` (a NIP-73 external identifier) or `r` (a URL
/// or free text); the spec asks for it with SHOULD, so a
/// text highlight with no source is still accepted, but
/// with no content or with `comment` (a quote highlight)
/// the source is the only thing identifying what was
/// highlighted and it is required. Attribution uses `p`
/// with a final `author`/`editor` role (spec example:
/// `["p", &lt;pubkey&gt;, &lt;relay&gt;, "author"]`), optional
/// `context` with the surrounding text and optional
/// `comment` with the highlighter's own words. In a quote
/// highlight the spec requires with MUST telling mentions
/// apart from source/attribution: a mention `p` carries
/// the `mention` role, an `r` from the comment carries
/// `mention` and the source URL carries `source`; here that
/// is enforced by requiring a role on every `p` and a mark
/// on every `r` when there is a `comment`, at most one
/// `source` `r`, and with no `comment` there are no
/// mentions to tell apart (`mention` is not allowed). The
/// relay validates the shape, stores, broadcasts and
/// filters by `#e`/`#a`/`#i`/`#r`/`#p`; how the quote is
/// rendered is up to the client. Unknown tags pass through.
library;

import 'event.dart';

/// Kind of the NIP-84 highlight.
const kindHighlight = 9802;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coordinate = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);
// NIP-73 external identifier: type prefix + value
// (isbn:..., doi:..., podcast:guid:..., geo:...), no spaces.
final _external = RegExp(r'^[a-z][a-z0-9-]*:\S+$');

bool _hintRelay(String value) {
  if (value.isEmpty) return true; // gap for the role/mark
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

bool _hintWeb(String value) {
  if (value.isEmpty) return true;
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Null when the event is not a highlight or is well
/// formed; the rejection reason otherwise.
String? invalidHighlightReason(Event event) {
  if (event.kind != kindHighlight) return null;
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-84)';

  // context/comment: at most one each, with its text.
  String? commentText;
  for (final name in ['context', 'comment']) {
    final found = tags(name);
    if (found.length > 1) {
      return invalid('tag $name duplicado en destacado');
    }
    if (found.isNotEmpty) {
      final tag = found.single;
      if (tag.length != 2 || tag[1].trim().isEmpty) {
        return invalid(
          'tag $name debe ser ["$name", <texto>] '
          'no vacío en destacado',
        );
      }
      if (name == 'comment') commentText = tag[1];
    }
  }
  final isQuote = commentText != null;

  // e source: hex64 id, optional ws(s) hint and pubkey hint.
  final es = tags('e');
  final idsE = <String>{};
  for (final tag in es) {
    if (tag.length < 2 ||
        tag.length > 4 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length >= 3 && !_hintRelay(tag[2])) ||
        (tag.length == 4 && tag[3].isNotEmpty && !_hex64.hasMatch(tag[3]))) {
      return invalid(
        'tag e de destacado debe ser id hex64 con '
        'relay hint ws(s) y pubkey hint hex64 opcionales',
      );
    }
    if (!idsE.add(tag[1])) {
      return invalid('tag e repetido en destacado');
    }
  }

  // a source: kind:pubkey:d coordinate, optional ws(s) hint.
  final as = tags('a');
  final coordsA = <String>{};
  for (final tag in as) {
    final coord = tag.length >= 2 ? _coordinate.firstMatch(tag[1]) : null;
    if (tag.length < 2 ||
        tag.length > 3 ||
        coord == null ||
        int.parse(coord.group(1)!) > 65535 ||
        (tag.length == 3 && !_hintRelay(tag[2]))) {
      return invalid(
        'tag a de destacado debe ser coordenada '
        'kind:pubkey:d con relay hint ws(s) opcional',
      );
    }
    if (!coordsA.add(tag[1])) {
      return invalid('tag a repetido en destacado');
    }
  }

  // i source: NIP-73 external identifier, optional web hint.
  final ies = tags('i');
  final idsI = <String>{};
  for (final tag in ies) {
    if (tag.length < 2 ||
        tag.length > 3 ||
        !_external.hasMatch(tag[1]) ||
        (tag.length == 3 && !_hintWeb(tag[2]))) {
      return invalid(
        'tag i de destacado debe ser identificador '
        'externo NIP-73 (tipo:valor) con hint http(s) opcional',
      );
    }
    if (!idsI.add(tag[1])) {
      return invalid('tag i repetido en destacado');
    }
  }

  // r source/mention: URL or free text (NIP-84 allows it;
  // that is why profile.dart does not demand an http(s) URL
  // from this kind). Final source/mention mark depending on
  // whether there is a comment or not.
  final rs = tags('r');
  final rValues = <String>{};
  var rSources = 0;
  for (final tag in rs) {
    if (tag.length < 2 || tag.length > 3 || tag[1].trim().isEmpty) {
      return invalid(
        'tag r de destacado debe ser ["r", <URL o '
        'texto>] con marca source/mention opcional',
      );
    }
    final mark = tag.length == 3 ? tag[2] : null;
    if (mark != null && mark != 'source' && mark != 'mention') {
      return invalid(
        'marca de tag r de destacado debe ser '
        'source o mention: $mark',
      );
    }
    if (isQuote && mark == null) {
      return invalid(
        'destacado con comment: todo tag r lleva '
        'marca source (la fuente) o mention (del comentario)',
      );
    }
    if (!isQuote && mark == 'mention') {
      return invalid(
        'tag r mention sin comment: la mención '
        'solo existe en el quote highlight',
      );
    }
    if (mark == 'source') rSources++;
    if (!rValues.add(tag[1])) {
      return invalid('tag r repetido en destacado');
    }
  }
  if (rSources > 1) {
    return invalid('destacado con más de un tag r source');
  }

  // p attribution/mention: hex64 pubkey, ws(s) hint and
  // final author/editor/mention role (the NIP-84 example
  // shape).
  final seenP = <String>{};
  for (final tag in tags('p')) {
    if (tag.length < 2 || tag.length > 4 || !_hex64.hasMatch(tag[1])) {
      return invalid(
        'tag p de destacado debe ser pubkey hex64 '
        'con relay hint ws(s) y rol opcionales',
      );
    }
    if (tag.length == 3 &&
        const {'author', 'editor', 'mention'}.contains(tag[2])) {
      return invalid(
        'el rol del tag p va como 4.º elemento, '
        'después del relay hint (puede ir vacío): '
        '["p", <pubkey>, "", "${tag[2]}"]',
      );
    }
    if (tag.length >= 3 && !_hintRelay(tag[2])) {
      return invalid(
        'relay hint del tag p de destacado debe '
        'ser ws(s) o vacío',
      );
    }
    final role = tag.length == 4 ? tag[3] : null;
    if (role != null &&
        role != 'author' &&
        role != 'editor' &&
        role != 'mention') {
      return invalid(
        'rol del tag p de destacado debe ser '
        'author, editor o mention: $role',
      );
    }
    if (isQuote && role == null) {
      return invalid(
        'destacado con comment: todo tag p lleva '
        'rol author/editor (atribución) o mention (mención)',
      );
    }
    if (!isQuote && role == 'mention') {
      return invalid(
        'tag p mention sin comment: la mención '
        'solo existe en el quote highlight',
      );
    }
    if (!seenP.add('${tag[1]}|${role ?? ''}')) {
      return invalid('tag p repetido en destacado');
    }
  }

  // Source present: e/a/i, or an r that is not a comment
  // mention. With no content (media) or with a comment it
  // is required; a bare text highlight gets in via the
  // SHOULD.
  final hasSource =
      es.isNotEmpty ||
      as.isNotEmpty ||
      ies.isNotEmpty ||
      rs.any((t) => t.length < 3 || t[2] == 'source');
  if (!hasSource && event.content.trim().isEmpty) {
    return invalid(
      'destacado sin contenido ni fuente: el '
      'content vacío es para media identificada por e/a/i/r',
    );
  }
  if (!hasSource && isQuote) {
    return invalid(
      'destacado con comment sin fuente e/a/i/r '
      'source que citar',
    );
  }
  return null;
}
