/// NIP-70: eventos protegidos, tag `["-"]`. Solo su autor puede
/// publicarlos en el relay, y para eso tiene que estar autenticado
/// en la conexión vía NIP-42 con la misma pubkey del evento. Un
/// repost (kind 6 o 16) tampoco puede embeber un protegido en su
/// contenido: eso lo republicaría de contrabando.
library;

import 'dart:convert';

import 'evento.dart';

/// true si el evento trae el tag de protección. La NIP lo define
/// como `["-"]` pelado; se acepta cualquier tag que empiece con
/// `-` para que `["-", "x"]` no sirva de bypass.
bool esProtegido(Evento evento) => evento.tieneTag('-');

/// true si es un repost (kind 6 de notas, kind 16 genérico) cuyo
/// contenido es el JSON de un evento protegido embebido.
bool repostEmbebeProtegido(Evento evento) {
  if (evento.kind != 6 && evento.kind != 16) return false;
  final contenido = evento.content.trim();
  if (!contenido.startsWith('{')) return false;
  dynamic embebido;
  try {
    embebido = jsonDecode(contenido);
  } catch (_) {
    return false; // no es JSON: no hay evento embebido que proteger
  }
  if (embebido is! Map) return false;
  final tags = embebido['tags'];
  if (tags is! List) return false;
  return tags.any((t) => t is List && t.isNotEmpty && t[0] == '-');
}
