/// NIP-70: protected events, marked with the `["-"]` tag. Only
/// their author may publish them to the relay, and to do so the
/// author must be authenticated on the connection through NIP-42
/// with the same pubkey as the event. A repost (kind 6 or 16)
/// must not embed a protected event in its content either: that
/// would republish it by smuggling it inside another event.
library;

import 'event.dart';
import 'limits.dart';

/// Returns true when the event carries the protection tag. The
/// NIP defines it as a bare `["-"]`; any tag starting with `-`
/// counts, so `["-", "x"]` cannot be used as a bypass.
bool isProtected(Event event) => event.hasTag('-');

/// Returns true when the event is a repost (kind 6 for notes,
/// kind 16 generic) whose content is the JSON of an embedded
/// protected event. Content that is not JSON, or that holds no
/// embedded event with the protection tag, returns false.
bool repostEmbedsProtected(Event event) {
  if (event.kind != 6 && event.kind != 16) return false;
  final content = event.content.trim();
  if (!content.startsWith('{')) return false;
  dynamic embedded;
  try {
    embedded = boundedJsonDecode(content);
  } catch (_) {
    return false; // not JSON: no embedded event to protect
  }
  if (embedded is! Map) return false;
  final tags = embedded['tags'];
  if (tags is! List) return false;
  return tags.any((t) => t is List && t.isNotEmpty && t[0] == '-');
}
