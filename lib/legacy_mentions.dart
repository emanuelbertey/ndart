/// NIP-08: legacy `#[index]` mentions in the `content` of a
/// kind 1 note (deprecated in favor of NIP-27, but old notes
/// still use it and a reading client has to handle them).
/// This is client-side handling: when creating, the client
/// adds the `p` tag (mentioned pubkey) or `e` tag (mentioned
/// event) to the tags and replaces the textual reference with
/// `#[index]`, where index is the 0-based position of that tag
/// in the array. When reading, it may replace each valid
/// `#[index]` with the pubkey/id or a link.
///
/// Where the index is out of range, or points at a tag that is
/// not `e`/`p` (nor another tag declaring support for this
/// notation), the client must NOT replace it: it is shown as
/// normal text. Here that is literal: an invalid reference is
/// not a mention and stays as text.
///
/// The relay neither requires nor rejects any of this: it
/// stores/forwards the note and serves it through the `#p`/
/// `#e` filters of whatever tags it carries, as with NIP-27.
library;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _mentionPattern = RegExp(r'#\[([0-9]+)\]');

/// `text.substring(start, end) == '#[$tagIndex]'`.
///
/// A valid legacy mention found in a text. [start]/[end] are
/// Dart String indices into the original text, so
/// `text.substring(start, end)` is the `#[index]` reference.
class LegacyMention {
  const LegacyMention(
    this.tagIndex,
    this.start,
    this.end,
    this.type,
    this.value,
  );

  /// 0-based position of the referenced tag in the tag array.
  final int tagIndex;

  /// Start index of the reference in the original text.
  final int start;

  /// End index (exclusive) of the reference in the text.
  final int end;

  /// `p` (pubkey) or `e` (event id).
  final String type;

  /// Mentioned pubkey or id, lowercase hex64.
  final String value;
}

/// Extracts the valid `#[index]` mentions from [content]
/// against [tags], in order of appearance. It is not a mention
/// (it stays free text, with no replacement) if: the index has
/// leading zeros or is huge, it is out of range, the referenced
/// tag is not `e`/`p`, or its value is not lowercase hex64.
List<LegacyMention> extractLegacyMentions(
  String content,
  List<List<String>> tags,
) {
  final mentions = <LegacyMention>[];
  for (final m in _mentionPattern.allMatches(content)) {
    final digits = m.group(1)!;
    // Canonical form: no leading zeros (except 0 itself) and no
    // int overflow when parsing an absurd index.
    if (digits.length > 9 || (digits.length > 1 && digits.startsWith('0'))) {
      continue;
    }
    final index = int.parse(digits);
    if (index >= tags.length) continue;
    final tag = tags[index];
    if (tag.length < 2 || (tag[0] != 'e' && tag[0] != 'p')) continue;
    if (!_hex64.hasMatch(tag[1])) continue;
    mentions.add(LegacyMention(index, m.start, m.end, tag[0], tag[1]));
  }
  return mentions;
}

/// Replaces each valid mention with whatever [replacement]
/// returns (for example `@name` or a link from the reading
/// client) and leaves the rest untouched, invalid mentions
/// included as text.
String replaceLegacyMentions(
  String content,
  List<List<String>> tags,
  String Function(LegacyMention) replacement,
) {
  final mentions = extractLegacyMentions(content, tags);
  if (mentions.isEmpty) return content;
  final output = StringBuffer();
  var cursor = 0;
  for (final mention in mentions) {
    output.write(content.substring(cursor, mention.start));
    output.write(replacement(mention));
    cursor = mention.end;
  }
  output.write(content.substring(cursor));
  return output.toString();
}

/// Creator side: prepares the mention of [value] (a pubkey if
/// [type] is `p`, an event id if it is `e`) over [tags].
/// Returns the `#[index]` text to put in the content and the
/// resulting tags: if an equal tag already existed, its index
/// is reused without duplicating it; otherwise the tag is
/// appended at the end. [tags] is not mutated. An invalid type
/// or value is an error by the calling client, not free text:
/// it throws ArgumentError.
({String text, List<List<String>> tags}) legacyMention(
  List<List<String>> tags,
  String type,
  String value,
) {
  if (type != 'e' && type != 'p') {
    throw ArgumentError('NIP-08: tipo debe ser e o p, no $type');
  }
  if (!_hex64.hasMatch(value)) {
    throw ArgumentError('NIP-08: valor debe ser hex64: $value');
  }
  for (var i = 0; i < tags.length; i++) {
    if (tags[i].length >= 2 && tags[i][0] == type && tags[i][1] == value) {
      return (text: '#[$i]', tags: tags);
    }
  }
  return (
    text: '#[${tags.length}]',
    tags: [
      ...tags,
      [type, value],
    ],
  );
}
