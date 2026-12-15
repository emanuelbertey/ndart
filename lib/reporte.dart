/// NIP-56 Reportes, parte relay: kind 1984 señala contenido
/// objetable. MUST de la spec: tag `p` con la pubkey reportada y
/// tipo de reporte como 3.er elemento del tag `e`/`p`/`x`
/// reportado (nudity/malware/profanity/illegal/spam/impersonation/
/// other); si se reporta una nota va también su tag `e`; un tag
/// `x` (hash del blob) exige el `e` del evento que lo contiene y
/// admite `server` con la URL del media server. Tags `L`/`l`
/// (NIP-32) opcionales para calificar. El relay valida la forma,
/// guarda/difunde/filtra por `#p`/`#e`/`#x`/`#l`; NO modera
/// automático con reportes (la spec lo desaconseja: se pueden
/// falsear; decide un admin, p. ej. con NIP-86).
///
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

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// Los tipos de reporte válidos de NIP-56, tal como van en el
/// 3.er elemento del tag `e`/`p`/`x` reportado.
///
/// The valid NIP-56 report types, as they appear in the third
/// element of the reported `e`/`p`/`x` tag.
const tiposReporte = {
  'nudity',
  'malware',
  'profanity',
  'illegal',
  'spam',
  'impersonation',
  'other',
};

/// null si no es reporte o si está bien formado; motivo si no.
///
/// Why [evento] is a malformed kind 1984 report, or null when it
/// is well formed or not a report at all. A well-formed report
/// has a `p` tag with the reported pubkey (hex64), hex64 `e`/`x`
/// tags when present (an `x` blob hash also needs the `e` of
/// the event containing it), at least one valid report type
/// from [tiposReporte] as the third element of an `e`/`p`/`x`
/// tag, an http(s) URL in any `server` tag, and NIP-32 `l`
/// labels whose namespace, when given, is declared by an `L`
/// tag.
String? motivoReporteInvalido(Evento evento) {
  if (evento.kind != 1984) return null;
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  // p obligatorio (MUST), pubkey hex64.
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
  // x = hash del blob; sin el e que lo contiene no se acepta.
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
  // Tipo de reporte: 3.er elemento de e/p/x. Si un tag lo trae
  // tiene que ser un tipo válido, y al menos uno tiene que traerlo
  // (en kind 1984 ese lugar no es relay hint ni marker).
  var conTipo = false;
  for (final nombre in ['e', 'p', 'x']) {
    for (final t in tags(nombre)) {
      if (t.length >= 3 && t[2].isNotEmpty) {
        if (!tiposReporte.contains(t[2])) {
          return 'invalid: tipo de reporte "${t[2]}" no es '
              '${tiposReporte.join('/')} (NIP-56)';
        }
        conTipo = true;
      }
    }
  }
  if (!conTipo) {
    return 'invalid: reporte sin tipo en el 3.er elemento de '
        'e/p/x (NIP-56)';
  }
  for (final t in tags('server')) {
    if (t.length < 2 ||
        !(t[1].startsWith('https://') || t[1].startsWith('http://'))) {
      return 'invalid: tag server de reporte no es URL http(s) (NIP-56)';
    }
  }
  // NIP-32: L declara namespace, l etiqueta (con su namespace
  // como 3.er elemento si lo trae, que tiene que estar declarado).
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
