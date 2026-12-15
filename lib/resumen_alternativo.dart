/// NIP-31, parte relay: resumen legible para kinds desconocidos.
///
/// Forma de la spec: `["alt", <resumen en texto plano>]` en un
/// evento de un kind custom que no se lee como texto, para que
/// un cliente que solo conoce kind 1 pueda mostrar de qué se
/// trata cuando el evento aparece referenciado. Mostrarlo (o
/// no) es del cliente; el relay guarda y difunde tal cual.
///
/// La spec está marcada `unrecommended` ("unnecessarily
/// bloated") y el tag es un SHOULD del cliente que crea el
/// kind, no un requisito del relay: sin `alt` el evento entra
/// igual, porque el relay no sabe qué kinds son "custom" para
/// cada cliente ni puede exigir un resumen a kinds conocidos
/// que ya lo traen por su propia NIP (p. ej. 1063/21/64).
///
/// Acá se valida la forma donde aparezca: a lo sumo un tag
/// (dos resúmenes serían ambiguos para el cliente que muestra
/// el fallback), exactamente dos elementos y resumen no vacío
/// ni solo espacios. Que sea "corto" es recomendación sin
/// número en la spec, no un límite: un resumen largo entra y
/// el cliente lo recorta al mostrar. Como no es tag de una
/// letra, no se filtra por `#alt` (NIP-01/12). Archivo (94),
/// video (71) y billetera (13194) ya rechazaban su `alt` con
/// su propio mensaje; este validador corre después de esos
/// para no cambiarles el rechazo.
///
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

import 'evento.dart';

/// null si el evento está bien formado según NIP-31.
///
/// Returns `null` when [evento] is well formed under NIP-31,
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
String? motivoResumenAlternativoInvalido(Evento evento) {
  if (!evento.tieneTag('alt')) return null;
  var vistos = 0;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'alt') continue;
    vistos++;
    if (vistos > 1) {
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
