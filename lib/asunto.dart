/// NIP-14, parte relay: asunto de una nota de texto.
///
/// Forma de la spec: `["subject", <string>]` en eventos
/// kind 1, para que los clientes muestren el hilo como una
/// lista de correos y repliquen (o adornen con `Re:`) el
/// asunto al responder. Esa replicación es del cliente; el
/// relay guarda y difunde el evento tal cual.
///
/// Acá se valida la forma solo en kind 1: a lo sumo un tag
/// (dos asuntos serían ambiguos para la lista de hilos),
/// exactamente dos elementos, valor no vacío y de una sola
/// línea (sin saltos ni controles: es una línea de asunto).
/// Que convenga que mida menos de 80 caracteres es una
/// recomendación de la spec ("generally"), no un límite:
/// un asunto más largo entra igual y el cliente lo recorta
/// al mostrar. En otros kinds el tag `subject` tiene otros
/// dueños (p. ej. NIP-34 en parches) y no se toca acá.
/// Como no es tag de una letra, no se filtra por
/// `#subject` (NIP-01/12).
///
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

import 'evento.dart';

/// null si el evento está bien formado según NIP-14.
///
/// Returns null when [evento] is well formed under NIP-14,
/// or a human-readable rejection reason otherwise. Events
/// other than kind 1, and kind 1 events without a `subject`
/// tag, always pass.
String? motivoAsuntoInvalido(Evento evento) {
  if (evento.kind != 1 || !evento.tieneTag('subject')) return null;
  var vistos = 0;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'subject') continue;
    vistos++;
    if (vistos > 1) {
      return 'invalid: tag subject duplicado (NIP-14)';
    }
    if (t.length != 2) {
      return 'invalid: tag subject debe ser '
          '["subject", <string>] (NIP-14)';
    }
    final asunto = t[1];
    if (asunto.trim().isEmpty) {
      return 'invalid: asunto vacío, omití el tag subject '
          '(NIP-14)';
    }
    for (final c in asunto.codeUnits) {
      if (c < 0x20 || c == 0x7f) {
        return 'invalid: asunto de una sola línea, sin '
            'saltos ni controles (NIP-14)';
      }
    }
  }
  return null;
}
