/// NIP-70: eventos protegidos, tag `["-"]`. Solo su autor puede
/// publicarlos en el relay, y para eso tiene que estar autenticado
/// en la conexión vía NIP-42 con la misma pubkey del evento. Un
/// repost (kind 6 o 16) tampoco puede embeber un protegido en su
/// contenido: eso lo republicaría de contrabando.
///
/// NIP-70: protected events, marked with the `["-"]` tag. Only
/// their author may publish them to the relay, and to do so the
/// author must be authenticated on the connection through NIP-42
/// with the same pubkey as the event. A repost (kind 6 or 16)
/// must not embed a protected event in its content either: that
/// would republish it by smuggling it inside another event.
library;


import 'evento.dart';
import 'limites.dart';

/// true si el evento trae el tag de protección. La NIP lo define
/// como `["-"]` pelado; se acepta cualquier tag que empiece con
/// `-` para que `["-", "x"]` no sirva de bypass.
///
/// Returns true when the event carries the protection tag. The
/// NIP defines it as a bare `["-"]`; any tag starting with `-`
/// counts, so `["-", "x"]` cannot be used as a bypass.
bool esProtegido(Evento evento) => evento.tieneTag('-');

/// true si es un repost (kind 6 de notas, kind 16 genérico) cuyo
/// contenido es el JSON de un evento protegido embebido.
///
/// Returns true when the event is a repost (kind 6 for notes,
/// kind 16 generic) whose content is the JSON of an embedded
/// protected event. Content that is not JSON, or that holds no
/// embedded event with the protection tag, returns false.
bool repostEmbebeProtegido(Evento evento) {
  if (evento.kind != 6 && evento.kind != 16) return false;
  final contenido = evento.content.trim();
  if (!contenido.startsWith('{')) return false;
  dynamic embebido;
  try {
    embebido = jsonDecodeAcotado(contenido);
  } catch (_) {
    return false; // no es JSON: no hay evento embebido que proteger
  }
  if (embebido is! Map) return false;
  final tags = embebido['tags'];
  if (tags is! List) return false;
  return tags.any((t) => t is List && t.isNotEmpty && t[0] == '-');
}
