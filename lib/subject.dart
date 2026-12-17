/// NIP-14, relay side: subject of a text note.
///
/// Spec shape: `["subject", <string>]` on kind 1 events, so
/// clients can show the thread like an email list and copy
/// (or decorate with `Re:`) the subject when replying. That
/// copying is the client's job; the relay stores and relays
/// the event as-is.
///
/// The shape is validated on kind 1 only: at most one tag
/// (two subjects would be ambiguous for the thread list),
/// exactly two elements, and a non-empty single-line value
/// (no line breaks or control characters: it is a subject
/// line). Keeping it under 80 characters is a spec
/// recommendation ("generally"), not a limit: a longer
/// subject is still accepted and the client truncates it for
/// display. On other kinds the `subject` tag belongs to other
/// specs (e.g. NIP-34 patches) and is not touched here. As it
/// is not a single-letter tag, it cannot be filtered by
/// `#subject` (NIP-01/12).
library;

import 'event.dart';

/// Returns null when [event] is well formed under NIP-14,
/// or a human-readable rejection reason otherwise. Events
/// other than kind 1, and kind 1 events without a `subject`
/// tag, always pass.
String? invalidSubjectReason(Event event) {
  if (event.kind != 1 || !event.hasTag('subject')) return null;
  var seen = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'subject') continue;
    seen++;
    if (seen > 1) {
      return 'invalid: tag subject duplicado (NIP-14)';
    }
    if (t.length != 2) {
      return 'invalid: tag subject debe ser '
          '["subject", <string>] (NIP-14)';
    }
    final subject = t[1];
    if (subject.trim().isEmpty) {
      return 'invalid: asunto vacío, omití el tag subject '
          '(NIP-14)';
    }
    for (final c in subject.codeUnits) {
      if (c < 0x20 || c == 0x7f) {
        return 'invalid: asunto de una sola línea, sin '
            'saltos ni controles (NIP-14)';
      }
    }
  }
  return null;
}
