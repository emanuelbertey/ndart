/// NIP-32 Etiquetas, parte relay: kind 1985 adjunta etiquetas
/// (`l`) de un namespace (`L`) a uno o más objetivos (`e`/`p`/
/// `a`/`r`/`t`: evento, persona, direccionable, URL/relay, tema).
/// MUST de la spec: el 1985 trae al menos un objetivo; si trae
/// `L`, cada `l` incluye como 3.er elemento una marca que
/// coincide con algún `L` del mismo evento (sin `L`, la marca
/// es SHOULD y sin marca se implica `ugc`, así que se acepta).
/// `L`/`l` también van en otros kinds como auto-reporte (la
/// etiqueta refiere al propio evento): ahí rige la misma regla
/// de marca. El relay valida la forma y guarda/difunde/filtra
/// por `#L`/`#l`/`#e`/`#p`/`#a`/`#r`/`#t`; no juzga si la
/// etiqueta es cierta (moderación distribuida: decide quien lee).
///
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

import 'evento.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _coord = RegExp(r'^(\d+):([0-9a-f]{64}):(.*)$', dotAll: true);

/// null si está bien formado (o no usa etiquetas); motivo si no.
///
/// Returns null when [evento] is well formed (or does not
/// use labels); otherwise a rejection reason starting with
/// `invalid:`, ready to send back to the client.
String? motivoEtiquetaInvalida(Evento evento) {
  // El l del fragmento de código 1337 es el lenguaje
  // (NIP-C0, codigo.dart), no una etiqueta NIP-32.
  if (evento.kind == 1337) return null;
  // Fuera del 1985 solo importan L/l (ver Evento.nombresTags).
  if (evento.kind != 1985 && !evento.tieneTag('L') && !evento.tieneTag('l')) {
    return null;
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  final namespaces = <String>{};
  for (final t in tags('L')) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: tag L sin namespace (NIP-32)';
    }
    namespaces.add(t[1]);
  }
  final etiquetas = tags('l');
  for (final t in etiquetas) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: tag l sin etiqueta (NIP-32)';
    }
    // Con L declarado, la marca del l es MUST y tiene que
    // coincidir con un L; sin L se acepta con o sin marca
    // (ugc implícito). El kind 1984 es más estricto en
    // reporte.dart y sigue rechazando marca sin L.
    if (namespaces.isNotEmpty && (t.length < 3 || !namespaces.contains(t[2]))) {
      return 'invalid: etiqueta l sin marca de un namespace L '
          'declarado (NIP-32)';
    }
  }
  if (evento.kind != 1985) return null;

  if (etiquetas.isEmpty) {
    return 'invalid: etiqueta kind 1985 sin tag l (NIP-32)';
  }
  var objetivos = 0;
  for (final t in tags('e')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: objetivo e de etiqueta no es id hex64 (NIP-32)';
    }
    objetivos++;
  }
  for (final t in tags('p')) {
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
      return 'invalid: objetivo p de etiqueta no es pubkey hex64 '
          '(NIP-32)';
    }
    objetivos++;
  }
  for (final t in tags('a')) {
    if (t.length < 2 || !_coord.hasMatch(t[1])) {
      return 'invalid: objetivo a de etiqueta no es coordenada '
          'kind:pubkey:d (NIP-32)';
    }
    objetivos++;
  }
  for (final t in tags('r')) {
    final uri = t.length >= 2 ? Uri.tryParse(t[1]) : null;
    if (uri == null ||
        !{'http', 'https', 'ws', 'wss'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      return 'invalid: objetivo r de etiqueta no es URL (NIP-32)';
    }
    objetivos++;
  }
  for (final t in tags('t')) {
    if (t.length < 2 || t[1].isEmpty) {
      return 'invalid: objetivo t de etiqueta sin tema (NIP-32)';
    }
    objetivos++;
  }
  if (objetivos == 0) {
    return 'invalid: etiqueta kind 1985 sin objetivo e/p/a/r/t '
        '(NIP-32)';
  }
  return null;
}
