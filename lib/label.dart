/// NIP-32 labeling, relay side: kind 1985 attaches labels
/// (`l`) from a namespace (`L`) to one or more targets
/// (`e`/`p`/`a`/`r`/`t`: event, person, addressable event,
/// URL/relay, topic). Spec MUST: a 1985 event carries at
/// least one target; if it carries `L`, every `l` includes
/// as its third element a mark matching some `L` of the same
/// event (without `L` the mark is a SHOULD and a missing
/// mark implies `ugc`, so it is accepted). `L`/`l` may also
/// appear on other kinds as a self-report (the label refers
/// to the event itself), where the same mark rule applies.
/// The relay validates the shape and stores, broadcasts and
/// filters by `#L`/`#l`/`#e`/`#p`/`#a`/`#r`/`#t`; it does not
/// judge whether the label is true (distributed moderation:
/// the reader decides).
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coord = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);

/// Returns null when [event] is well formed (or does not
/// use labels); otherwise a rejection reason starting with
/// `invalid:`, ready to send back to the client.
String? invalidLabelReason(Event event) {
  // The `l` of a kind 1337 code snippet is the language
  // (NIP-C0, code.dart), not a NIP-32 label.
  if (event.kind == 1337) return null;
  // Outside kind 1985 only `L`/`l` matter (see Event.tagNames).
  if (event.kind != 1985 && !event.hasTag('L') && !event.hasTag('l')) {
    return null;
  }
  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
      ];

  final namespaces = <String>{};
  for (final t in tags('L')) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: tag L sin namespace (NIP-32)';
    }
    namespaces.add(t[1]);
  }
  final labels = tags('l');
  for (final t in labels) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: tag l sin etiqueta (NIP-32)';
    }
    // With `L` declared, the `l` mark is a MUST and has to
    // match an `L`; without `L` it is accepted with or
    // without a mark (implicit `ugc`). Kind 1984 is stricter
    // in report.dart and still rejects a mark without `L`.
    if (namespaces.isNotEmpty && (t.length < 3 || !namespaces.contains(t[2]))) {
      return 'invalid: etiqueta l sin marca de un namespace L '
          'declarado (NIP-32)';
    }
  }
  if (event.kind != 1985) return null;

  if (labels.isEmpty) {
    return 'invalid: etiqueta kind 1985 sin tag l (NIP-32)';
  }
  var targets = 0;
  for (final t in tags('e')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: objetivo e de etiqueta no es id hex64 (NIP-32)';
    }
    targets++;
  }
  for (final t in tags('p')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: objetivo p de etiqueta no es pubkey hex64 '
          '(NIP-32)';
    }
    targets++;
  }
  for (final t in tags('a')) {
    if (t.length < 2 || !_coord.hasMatch(t[1])) {
      return 'invalid: objetivo a de etiqueta no es coordenada '
          'kind:pubkey:d (NIP-32)';
    }
    targets++;
  }
  for (final t in tags('r')) {
    final uri = t.length >= 2 ? Uri.tryParse(t[1]) : null;
    if (uri == null ||
        !{'http', 'https', 'ws', 'wss'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      return 'invalid: objetivo r de etiqueta no es URL (NIP-32)';
    }
    targets++;
  }
  for (final t in tags('t')) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: objetivo t de etiqueta sin tema (NIP-32)';
    }
    targets++;
  }
  if (targets == 0) {
    return 'invalid: etiqueta kind 1985 sin objetivo e/p/a/r/t '
        '(NIP-32)';
  }
  return null;
}
