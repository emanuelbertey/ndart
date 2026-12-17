/// NIP-31, relay side: a human-readable summary for unknown
/// kinds.
///
/// The spec's shape is `["alt", "plain-text summary"]` on an
/// event of a custom kind that does not read as text, so a
/// client that only knows kind 1 can show what the event is
/// about when it appears referenced. Whether to display it
/// is the client's choice; the relay stores and relays the
/// event as published.
///
/// The spec is marked `unrecommended` ("unnecessarily
/// bloated") and the tag is a SHOULD for the client creating
/// the kind, not a relay requirement: without `alt` the
/// event is still accepted, because the relay does not know
/// which kinds are "custom" for each client and cannot demand
/// a summary from known kinds that already carry one under
/// their own NIP (for example 1063/21/64).
///
/// The shape is validated wherever it appears: at most one
/// tag (two summaries would be ambiguous for the client
/// showing the fallback), exactly two elements, and a summary
/// that is neither empty nor only whitespace. Being "short"
/// is a recommendation with no number in the spec, not a
/// limit: a long summary is accepted and the client trims it
/// when displaying. Since it is not a single-letter tag, it
/// is not filtered by `#alt` (NIP-01/12). File metadata (94),
/// video (71), and wallet (13194) events already rejected
/// their `alt` with their own message; this validator runs
/// after those so their rejection does not change.
library;

import 'event.dart';

/// Returns `null` when [event] is well formed under NIP-31,
/// and the rejection reason otherwise.
///
/// An event with no `alt` tag is always fine: the summary is
/// a SHOULD for the client creating a custom kind, not a
/// relay requirement, so unknown kinds are accepted without
/// one. When an `alt` tag does appear, there must be at most
/// one, it must hold exactly the summary as its second
/// element, and that summary must be non-empty plain text
/// with no control characters other than newlines. Its
/// length is not capped: "short" has no number in the spec.
String? invalidAltSummaryReason(Event event) {
  if (!event.hasTag('alt')) return null;
  var seen = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'alt') continue;
    seen++;
    if (seen > 1) {
      return 'invalid: tag alt duplicado (NIP-31)';
    }
    if (t.length != 2) {
      return 'invalid: tag alt debe ser '
          '["alt", <resumen>] (NIP-31)';
    }
    if (t[1].trim().isEmpty) {
      return 'invalid: resumen alt vacío, omití el tag '
          '(NIP-31)';
    }
    for (final c in t[1].codeUnits) {
      if ((c < 0x20 && c != 0x0a) || c == 0x7f) {
        return 'invalid: resumen alt en texto plano, sin '
            'controles (NIP-31)';
      }
    }
  }
  return null;
}
