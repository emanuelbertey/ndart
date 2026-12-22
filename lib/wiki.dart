/// NIP-54 wiki, relay side: the addressable article kind
/// 30818 (several authors can write about the same topic;
/// the identity is the normalized `d` tag), the merge
/// request kind 818 and the addressable redirect kind
/// 30819. Replacement by author+kind+`d` and the `#d`/`#a`/
/// `#e`/`#p` filters are already handled by NIP-01/SQLite;
/// which article to show among versions (reactions, WoT,
/// lists) is the client's call. Here only the shape is
/// validated.
///
/// The `d` must arrive already normalized aTags the spec
/// requires: lowercase, spaces aTags `-`, punctuation/symbols
/// dropped, repeated `-` collapsed and no `-` at the edges;
/// non-ASCII letters (ñ, Cyrillic, Japanese) and digits are
/// preserved. Without that, "Bitcoin" and "bitcoin" would
/// be two different topics and the client's wikilink would
/// not find the article.
///
/// Article: non-empty Djot `content` (the relay does not
/// parse it, wikilinks belong to the client), optional
/// unique `title`/`summary`, and at most one `a`/`e`
/// reference to the original it was forked from, with a
/// `fork` or `defer` marker on both if a marker is used
/// (the spec asks for the two together to identify the
/// exact version). Merge 818: one `a` to the target 30818
/// article, one `p` to its author (it must match the
/// coordinate's), one `e` with a `source` marker to the
/// version to merge and at most one unmarked `e` to the
/// base version. Redirect 30819: normalized `d` and one
/// `a` to a 30818 of another topic (redirecting to itself
/// is a loop). Unknown tags pass through: clients add their
/// own (e.g. `category`, `published_at`) without the relay
/// understanding them.
library;

import 'event.dart';

/// Kind of the addressable NIP-54 wiki article.
const kindArticleWiki = 30818;

/// Kind of the NIP-54 wiki merge request.
const kindMergeWiki = 818;

/// Kind of the addressable NIP-54 wiki redirect.
const kindRedirectWiki = 30819;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _letterOrDigit = RegExp(r'^[\p{L}\p{M}\p{N}]$', unicode: true);
final _space = RegExp(r'^\s$');

/// Normalization of the NIP-54 `d` tag: lowercase, spaces
/// to `-`, punctuation/symbols dropped, `-` collapsed and
/// trimmed from the edges. "What's Up?" becomes "whats-up",
/// "Ñoño" becomes "ñoño".
String normalizeDTagWiki(String value) {
  final output = StringBuffer();
  var lastWasHyphen = true; // also trims the leading edge
  for (final rune in value.toLowerCase().runes) {
    final char = String.fromCharCode(rune);
    if (_letterOrDigit.hasMatch(char)) {
      output.write(char);
      lastWasHyphen = false;
    } else if (char == '-' || _space.hasMatch(char)) {
      if (!lastWasHyphen) {
        output.write('-');
        lastWasHyphen = true;
      }
    }
    // Punctuation and symbols are dropped, leaving no hyphen.
  }
  var result = output.toString();
  if (result.endsWith('-')) {
    result = result.substring(0, result.length - 1);
  }
  return result;
}

bool _isValidHint(String value) {
  if (value.isEmpty) return true; // slot for the marker
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Wiki coordinate `30818:<pubkey>:<normalized d>`; returns
/// (pubkey, d), or null when it does not have that shape.
(String, String)? _wikiCoordinate(String value) {
  final parts = value.split(':');
  if (parts.length < 3 || parts[0] != '$kindArticleWiki') return null;
  final pubkey = parts[1];
  final d = parts.sublist(2).join(':');
  if (!_hex64.hasMatch(pubkey) || d.isEmpty || d != normalizeDTagWiki(d)) {
    return null;
  }
  return (pubkey, d);
}

/// Null when [event] is not a wiki event or is well
/// formed; the rejection reason otherwise.
String? invalidWikiReason(Event event) {
  if (event.kind != kindArticleWiki &&
      event.kind != kindMergeWiki &&
      event.kind != kindRedirectWiki) {
    return null;
  }
  List<List<String>> tags(String name) => [
    for (final t in event.tags)
      if (t.isNotEmpty && t[0] == name) t,
  ];
  String invalid(String detail) => 'invalid: $detail (NIP-54)';

  // Single normalized `d` on article and redirect; the 818
  // merge is regular and carries no identity of its own.
  String? ownD;
  if (event.kind != kindMergeWiki) {
    final ds = tags('d');
    if (ds.length != 1 || ds.single.length != 2) {
      return invalid('wiki exige exactamente un tag d');
    }
    ownD = ds.single[1];
    if (ownD.isEmpty || ownD != normalizeDTagWiki(ownD)) {
      return invalid(
        'tag d de wiki no está normalizado: '
        '"$ownD" debería ser "${normalizeDTagWiki(ownD)}"',
      );
    }
  }

  if (event.kind == kindArticleWiki) {
    if (event.content.trim().isEmpty) {
      return invalid('artículo wiki sin contenido');
    }
    for (final name in ['title', 'summary']) {
      final found = tags(name);
      if (found.length > 1) {
        return invalid('tag $name duplicado en artículo wiki');
      }
      if (found.isNotEmpty &&
          (found.single.length != 2 || found.single[1].trim().isEmpty)) {
        return invalid(
          'tag $name vacío o con elementos de más '
          'en artículo wiki',
        );
      }
    }
    // Reference to the original: at most one `a` and one `e`,
    // with the same marker (fork/defer) on both or on neither.
    final aTags = tags('a');
    final eTags = tags('e');
    if (aTags.length > 1 || eTags.length > 1) {
      return invalid(
        'artículo wiki con más de una referencia '
        'a/e al original',
      );
    }
    String? markerA;
    if (aTags.isNotEmpty) {
      final tag = aTags.single;
      final coordinate = tag.length >= 2 ? _wikiCoordinate(tag[1]) : null;
      if (tag.length < 2 ||
          tag.length > 4 ||
          coordinate == null ||
          (tag.length >= 3 && !_isValidHint(tag[2]))) {
        return invalid(
          'referencia a de wiki debe ser coordenada '
          '30818:<pubkey>:<d> con relay hint ws(s) opcional',
        );
      }
      if (coordinate.$1 == event.pubkey && coordinate.$2 == ownD) {
        return invalid('artículo wiki que se referencia a sí mismo');
      }
      markerA = tag.length == 4 ? tag[3] : null;
    }
    String? markerE;
    if (eTags.isNotEmpty) {
      final tag = eTags.single;
      if (tag.length < 2 ||
          tag.length > 4 ||
          !_hex64.hasMatch(tag[1]) ||
          (tag.length >= 3 && !_isValidHint(tag[2]))) {
        return invalid(
          'referencia e de wiki debe ser id hex64 '
          'con relay hint ws(s) opcional',
        );
      }
      markerE = tag.length == 4 ? tag[3] : null;
    }
    for (final marker in [markerA, markerE]) {
      if (marker != null && marker != 'fork' && marker != 'defer') {
        return invalid(
          'marcador de wiki debe ser fork o defer: '
          '$marker',
        );
      }
    }
    if (markerA != markerE) {
      return invalid(
        'fork/defer de wiki va en el tag a y en el '
        'tag e a la vez, con el mismo marcador',
      );
    }
    return null;
  }

  if (event.kind == kindRedirectWiki) {
    final aTags = tags('a');
    if (aTags.length != 1) {
      return invalid(
        'redirect wiki exige exactamente un tag a '
        'al artículo destino',
      );
    }
    final tag = aTags.single;
    final coordinate = tag.length >= 2 ? _wikiCoordinate(tag[1]) : null;
    if (tag.length < 2 ||
        tag.length > 3 ||
        coordinate == null ||
        (tag.length == 3 && !_isValidHint(tag[2]))) {
      return invalid(
        'redirect wiki debe apuntar a coordenada '
        '30818:<pubkey>:<d> con relay hint ws(s) opcional',
      );
    }
    if (coordinate.$2 == ownD) {
      return invalid(
        'redirect wiki a su propio tema ($ownD) '
        'es un loop',
      );
    }
    return null;
  }

  // Merge 818: target (consistent a + p), required source
  // and optional base.
  final aTags = tags('a');
  if (aTags.length != 1) {
    return invalid(
      'merge wiki exige exactamente un tag a al '
      'artículo que se quiere modificar',
    );
  }
  final tagA = aTags.single;
  final coordinate = tagA.length >= 2 ? _wikiCoordinate(tagA[1]) : null;
  if (tagA.length < 2 ||
      tagA.length > 3 ||
      coordinate == null ||
      (tagA.length == 3 && !_isValidHint(tagA[2]))) {
    return invalid(
      'tag a de merge wiki debe ser coordenada '
      '30818:<pubkey>:<d> con relay hint ws(s) opcional',
    );
  }
  final ps = tags('p');
  if (ps.length != 1 ||
      ps.single.length < 2 ||
      ps.single.length > 3 ||
      !_hex64.hasMatch(ps.single[1]) ||
      (ps.single.length == 3 && !_isValidHint(ps.single[2]))) {
    return invalid(
      'merge wiki exige exactamente un tag p al '
      'autor destino, con relay hint ws(s) opcional',
    );
  }
  if (ps.single[1] != coordinate.$1) {
    return invalid(
      'tag p de merge wiki no es el autor de la '
      'coordenada destino',
    );
  }
  String? source;
  String? base;
  for (final tag in tags('e')) {
    if (tag.length < 2 ||
        tag.length > 4 ||
        !_hex64.hasMatch(tag[1]) ||
        (tag.length >= 3 && !_isValidHint(tag[2]))) {
      return invalid(
        'tag e de merge wiki debe ser id hex64 con '
        'relay hint ws(s) opcional',
      );
    }
    final marker = tag.length == 4 ? tag[3] : null;
    if (marker == 'source') {
      if (source != null) {
        return invalid('merge wiki con más de un e source');
      }
      source = tag[1];
    } else if (marker == null) {
      if (base != null) {
        return invalid('merge wiki con más de un e base');
      }
      base = tag[1];
    } else {
      return invalid(
        'marcador e de merge wiki debe ser source: '
        '$marker',
      );
    }
  }
  if (source == null) {
    return invalid(
      'merge wiki sin tag e con marcador source '
      '(la versión a mergear)',
    );
  }
  if (source == base) {
    return invalid('merge wiki con source igual a la versión base');
  }
  return null;
}
