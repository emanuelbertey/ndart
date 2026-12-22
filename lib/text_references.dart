/// NIP-27: `nostr:` references inside human-readable
/// `content` (kind 1, 30023, and the like). This is client
/// handling built on NIP-21: when writing, a mention goes
/// in the text as a `nostr:` URI holding a NIP-19 entity,
/// and tags are added only when the mentioned profile
/// should be notified or the reference should count as a
/// quote (`p` for profiles, the NIP-18 `q` for events);
/// without tags the mention still renders, it just does
/// not notify. When reading, a client can replace each
/// URI with a link or a preview.
///
/// The relay requires none of this: an invalid mention in
/// a note is free text and is accepted as is, and so is a
/// valid one without tags. What the relay does is store
/// and relay the note and serve it through the `#p`/`#q`
/// filters of whatever tags it carries.
library;

import 'nip19.dart';
import 'nip21.dart';

/// original: `text.substring(start, end) == uri`.
///
/// A valid reference found in a text. [start] and [end]
/// are Dart String indexes (UTF-16 code units) into the
/// original text, so `text.substring(start, end) == uri`.
class TextReference {
  /// Creates a reference spanning [start]..[end] in its
  /// source text, with [uri] as written there and [entity]
  /// as its decoded NIP-19 entity.
  const TextReference(this.uri, this.start, this.end, this.entity);

  /// The `nostr:` URI exactly as it appears in the text.
  final String uri;

  /// Start index of [uri] in the original text.
  final int start;

  /// End index of [uri] in the original text (exclusive).
  final int end;

  /// The decoded NIP-19 entity, never an `nsec`: NIP-21
  /// keeps private keys out of the URI, so one is not a
  /// reference either.
  final Nip19 entity;
}

bool _isAlphanumeric(int codeUnit) =>
    (codeUnit >= 0x30 && codeUnit <= 0x39) || // 0-9
    (codeUnit >= 0x41 && codeUnit <= 0x5a) || // A-Z
    (codeUnit >= 0x61 && codeUnit <= 0x7a); // a-z

/// Extracts the valid `nostr:` references from [text], in
/// order of appearance and without overlap. Anything that
/// does not validate — a touched checksum, an `nsec`, an
/// unknown entity, or a bare NIP-19 code without the
/// `nostr:` prefix — is not a reference and stays free
/// text, as the spec asks of clients without
/// autocomplete. Attached punctuation (parentheses,
/// commas) is not part of the URI because it is outside
/// the bech32 charset, while a letter stuck to the end
/// invalidates the whole thing: it is a different code,
/// not this one.
List<TextReference> extractReferences(String text) {
  final references = <TextReference>[];
  final lowerText = text.toLowerCase();
  var cursor = 0;
  while (true) {
    final start = lowerText.indexOf('nostr:', cursor);
    if (start < 0) break;
    // Glued to a word (`xnostr:…`) it is not a standalone URI.
    // Glued to a word, it is not a standalone URI.
    if (start > 0 && _isAlphanumeric(text.codeUnitAt(start - 1))) {
      cursor = start + 1;
      continue;
    }
    var end = start + 'nostr:'.length;
    while (end < text.length && _isAlphanumeric(text.codeUnitAt(end))) {
      end++;
    }
    final uri = text.substring(start, end);
    try {
      references.add(TextReference(uri, start, end, decodeNostrUri(uri)));
      cursor = end;
    } on FormatException {
      // Free text: keep scanning after the prefix, in case
      // a real reference follows inside or after it.
      cursor = start + 'nostr:'.length;
    }
  }
  return references;
}

/// Tags that notify the references in [text], deduplicated
/// and in order of appearance: `p` with the pubkey for
/// `npub`/`nprofile`, and the NIP-18 `q` for `note`/
/// `nevent` (id, plus the relay hint and author when the
/// entity carries them) and for `naddr` (the
/// `kind:author:d` coordinate and hint). An `nrelay`
/// mentions nobody and quotes no event, so it gets no tag.
/// The tags are optional per the spec: without them the
/// mention renders the same, it just does not notify.
List<List<String>> tagsForReferences(String text) {
  final tags = <List<String>>[];
  final seen = <String>{};
  void addTag(List<String> tag) {
    if (seen.add(tag.join('\x00'))) tags.add(tag);
  }

  for (final ref in extractReferences(text)) {
    final e = ref.entity;
    switch (e.type) {
      case 'npub':
      case 'nprofile':
        addTag(['p', e.special]);
      case 'note':
        addTag(['q', e.special]);
      case 'nevent':
        addTag([
          'q',
          e.special,
          if (e.relays.isNotEmpty || e.author != null)
            e.relays.isNotEmpty ? e.relays.first : '',
          if (e.author != null) e.author!,
        ]);
      case 'naddr':
        addTag([
          'q',
          '${e.kind}:${e.author}:${e.special}',
          if (e.relays.isNotEmpty) e.relays.first,
        ]);
    }
  }
  return tags;
}

/// Replaces each valid reference with whatever [replacement]
/// returns for it (for example a display name or a link
/// built by the reading client) and leaves the rest of
/// the text untouched, invalid mentions included.
String replaceReferences(
  String text,
  String Function(TextReference) replacement,
) {
  final references = extractReferences(text);
  if (references.isEmpty) return text;
  final output = StringBuffer();
  var cursor = 0;
  for (final ref in references) {
    output.write(text.substring(cursor, ref.start));
    output.write(replacement(ref));
    cursor = ref.end;
  }
  output.write(text.substring(cursor));
  return output.toString();
}
