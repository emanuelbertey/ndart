/// NIP-36, parte relay: contenido sensible con tag
/// `content-warning`.
///
/// Forma de la spec: `["content-warning", <motivo>?]`, donde
/// el motivo es opcional. El tag puede ir en cualquier kind
/// (la spec lo muestra en una nota kind 1 y foto/video ya lo
/// usan en 20/21): el cliente esconde el contenido hasta que
/// el lector lo aprueba, el relay solo guarda y difunde el
/// evento tal cual, sin censurar ni ocultar nada por su
/// cuenta. La calificación fina va con `L`/`l` de NIP-32
/// (namespace `content-warning` u otro), que ya valida
/// etiqueta.dart y sí es filtrable por `#L`/`#l`;
/// `content-warning` no es tag de una letra, así que no se
/// filtra por `#content-warning` (NIP-01/12).
///
/// Acá se valida la forma donde aparezca: a lo sumo un tag
/// (dos motivos serían ambiguos para el cliente que decide
/// qué mostrar), sin elementos de más, y si trae motivo no
/// puede ser vacío ni solo espacios (para eso va sin motivo).
/// Foto (NIP-68) y video (NIP-71) ya rechazaban duplicados
/// con su propio mensaje; este validador corre después de
/// esos para no cambiarles el rechazo.
///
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
/// another), which etiqueta.dart already validates and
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

import 'evento.dart';

/// null si el evento está bien formado según NIP-36.
///
/// Returns null if [evento] is well formed under NIP-36,
/// or the rejection reason (an `invalid: ... (NIP-36)`
/// message for the OK reply) when its `content-warning`
/// tag is duplicated, carries extra elements, or has an
/// empty or whitespace-only reason. Events without the
/// tag are always well formed: hiding flagged content is
/// the client's job, not the relay's.
String? motivoAvisoContenidoInvalido(Evento evento) {
  if (!evento.tieneTag('content-warning')) return null;
  var vistos = 0;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'content-warning') continue;
    vistos++;
    if (vistos > 1) {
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
