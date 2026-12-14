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
library;

import 'evento.dart';

/// null si el evento está bien formado según NIP-36.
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
