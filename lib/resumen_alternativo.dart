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
library;

import 'evento.dart';

/// null si el evento está bien formado según NIP-31.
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
