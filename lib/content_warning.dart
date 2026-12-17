/// NIP-36, relay side: sensitive content marked with the
/// `content-warning` tag.
///
/// Spec shape: `["content-warning", <reason>?]`, where the
/// reason is optional. The tag may appear on any kind (the
/// spec shows it on a kind 1 note, and photo/video already
/// use it on 20/21): the client hides the content until the
/// reader approves it, while the relay only stores and
/// broadcasts the event as-is, censoring or hiding nothing
/// on its own. Fine-grained labeling goes through the
/// NIP-32 `L`/`l` tags (namespace `content-warning` or
/// another), which label.dart already validates and
/// which are filterable by `#L`/`#l`; `content-warning` is
/// not a single-letter tag, so it cannot be filtered by
/// `#content-warning` (NIP-01/12).
///
/// Here the shape is validated wherever it appears: at
/// most one tag (two reasons would be ambiguous for the
/// client deciding what to show), no extra elements, and
/// if a reason is present it cannot be empty or
/// whitespace-only (that is what the bare tag is for).
/// Photo (NIP-68) and video (NIP-71) already rejected
/// duplicates with their own message; this validator runs
/// after those so their rejection does not change.
library;

import 'event.dart';

/// Returns null if [event] is well formed under NIP-36,
/// or the rejection reason (an `invalid: ... (NIP-36)`
/// message for the OK reply) when its `content-warning`
/// tag is duplicated, carries extra elements, or has an
/// empty or whitespace-only reason. Events without the
/// tag are always well formed: hiding flagged content is
/// the client's job, not the relay's.
String? invalidContentWarningReason(Event event) {
  if (!event.hasTag('content-warning')) return null;
  var seen = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'content-warning') continue;
    seen++;
    if (seen > 1) {
      return 'invalid: tag content-warning duplicado (NIP-36)';
    }
    if (t.length > 2) {
      return 'invalid: tag content-warning debe ser '
          '["content-warning", <motivo>?] (NIP-36)';
    }
    if (t.length == 2 && t[1].trim().isEmpty) {
      return 'invalid: motivo de content-warning vacío, '
          'omitilo o escribilo (NIP-36)';
    }
  }
  return null;
}
