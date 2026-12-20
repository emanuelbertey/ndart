/// NIP-50: the filter's `search` term. Free text: every term
/// must appear in the content, case-insensitively. The
/// `key:value` extensions (e.g. `include:spam`) are not
/// supported and are ignored, as the NIP requires for unknown
/// extensions; everything else is a search term.
library;

final _whitespace = RegExp(r'\s+');

/// The useful terms of a raw `search` string: lowercased,
/// split on whitespace, deduplicated (first-appearance order)
/// and with `key:value` extensions dropped. A `null` search,
/// or one with no useful terms, yields an empty list, which
/// matches any content.
List<String> searchTerms(String? search) {
  if (search == null) return const [];
  // Deduplicated (first-appearance order): each term becomes a
  // LIKE plus an FTS term in sql_query.dart, and a
  // 256-character search can repeat the same one ~50 times
  // without changing what matches. The result set is the same;
  // it just stops double-counting in short-term relevance.
  // The whitespace RegExp is built once, not per call: every
  // REQ with a `search` (and every SQL translation of one)
  // paid for compiling it again.
  final terms = <String>[];
  final seen = <String>{};
  for (final t in search.toLowerCase().split(_whitespace)) {
    if (t.isNotEmpty && !t.contains(':') && seen.add(t)) terms.add(t);
  }
  return terms;
}

/// Whether `content` satisfies `search`: every term from
/// [searchTerms] appears in the content,
/// case-insensitively. With no useful terms, it always
/// matches.
bool contentMatchesSearch(String content, String? search) {
  final lower = content.toLowerCase();
  return searchTerms(search).every(lower.contains);
}

/// A LIKE pattern with its wildcards escaped, to look for the
/// literal term inside `content` (LIKE is ASCII
/// case-insensitive; see sql_query.dart). The `%`, `_` and
/// `\` characters of the term are escaped with a backslash, so
/// they match themselves instead of acting as wildcards, and
/// the term is wrapped in `%` on both sides for a substring
/// match.
String likePattern(String term) =>
    '%${term.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
