/// NIP-56 Reporting, relay side: kind 1984 flags objectionable
/// content. The spec's MUSTs: a `p` tag with the reported
/// pubkey, and the report type as the third element of the
/// reported `e`/`p`/`x` tag (nudity, malware, profanity,
/// illegal, spam, impersonation or other); reporting a note
/// also carries its `e` tag; an `x` tag (the blob hash)
/// requires the `e` of the event that contains it and admits a
/// `server` tag with the media server URL. Optional `L`/`l`
/// tags (NIP-32) qualify the report further. The relay
/// validates the shape and stores, broadcasts and filters by
/// `#p`/`#e`/`#x`/`#l`; it does NOT moderate automatically on
/// reports (the spec advises against it: reports can be forged;
/// an admin decides, e.g. through NIP-86).
library;

import 'event.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// The valid NIP-56 report types, as they appear in the third
/// element of the reported `e`/`p`/`x` tag.
const reportTypes = {
  'nudity',
  'malware',
  'profanity',
  'illegal',
  'spam',
  'impersonation',
  'other',
};

/// Why [event] is a malformed kind 1984 report, or null when it
/// is well formed or not a report at all. A well-formed report
/// has a `p` tag with the reported pubkey (hex64), hex64 `e`/`x`
/// tags when present (an `x` blob hash also needs the `e` of
/// the event containing it), at least one valid report type
/// from [reportTypes] as the third element of an `e`/`p`/`x`
/// tag, an http(s) URL in any `server` tag, and NIP-32 `l`
/// labels whose namespace, when given, is declared by an `L`
/// tag.
String? invalidReportReason(Event event) {
  if (event.kind != 1984) return null;
  List<List<String>> tags(String name) => [
        for (final t in event.tags)
          if (t.isNotEmpty && t[0] == name) t
      ];

  // p is mandatory (MUST), hex64 pubkey.
  final ps = tags('p');
  if (ps.isEmpty) {
    return 'invalid: reporte kind 1984 sin tag p del reportado (NIP-56)';
  }
  for (final t in ps) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag p de reporte no es pubkey hex64 (NIP-56)';
    }
  }
  for (final t in tags('e')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag e de reporte no es id hex64 (NIP-56)';
    }
  }
  // x = blob hash; without the containing e it is not accepted.
  final xs = tags('x');
  for (final t in xs) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: tag x de reporte no es hash hex64 (NIP-56)';
    }
  }
  if (xs.isNotEmpty && tags('e').isEmpty) {
    return 'invalid: reporte de blob (x) sin tag e del evento '
        'que lo contiene (NIP-56)';
  }
  // Report type: third element of e/p/x. When a tag carries
  // one it must be a valid type, and at least one must carry it
  // (on kind 1984 that slot is neither relay hint nor marker).
  var withType = false;
  for (final name in ['e', 'p', 'x']) {
    for (final t in tags(name)) {
      if (t.length >= 3 && t[2].isNotEmpty) {
        if (!reportTypes.contains(t[2])) {
          return 'invalid: tipo de reporte "${t[2]}" no es '
              '${reportTypes.join('/')} (NIP-56)';
        }
        withType = true;
      }
    }
  }
  if (!withType) {
    return 'invalid: reporte sin tipo en el 3.er elemento de '
        'e/p/x (NIP-56)';
  }
  for (final t in tags('server')) {
    if (t.length < 2 ||
        !(t[1].startsWith('https://') || t[1].startsWith('http://'))) {
      return 'invalid: tag server de reporte no es URL http(s) (NIP-56)';
    }
  }
  // NIP-32: L declares a namespace, l labels (with its
  // namespace as third element when present, which must be
  // declared).
  final namespaces = {
    for (final t in tags('L'))
      if (t.length >= 2 && t[1].isNotEmpty) t[1]
  };
  for (final t in tags('L')) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: tag L de reporte sin namespace (NIP-56/32)';
    }
  }
  for (final t in tags('l')) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: tag l de reporte sin etiqueta (NIP-56/32)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !namespaces.contains(t[2])) {
      return 'invalid: etiqueta l con namespace "${t[2]}" no '
          'declarado en un tag L (NIP-56/32)';
    }
  }
  return null;
}
