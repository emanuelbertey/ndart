/// Qué grupos privados/ocultos no se sirven a un conjunto de
/// autenticados, cacheado por conjunto (cache_grupos.dart).
///
/// Which private/hidden NIP-29 groups must not be served to a
/// given set of authenticated pubkeys, cached per set
/// (see cache_grupos.dart).
library;

import 'reconstruccion_grupo.dart';
import 'sesion.dart';

/// Grupos cuyo contenido/metadata no debe servirse a quien está
/// autenticado como [autenticados] (privado/oculto sin membresía).
/// Cacheado por conjunto de autenticados en el cache global
/// del almacén (cache_grupos.dart): los sets devueltos se
/// comparten entre pedidos y no hay que mutarlos.
///
/// The groups whose content/metadata must not be served to
/// whoever is authenticated as [autenticados] (private or
/// hidden groups they are not a member of): `mensajes` holds
/// the private groups (their messages are withheld) and
/// `metadatos` the hidden ones (their metadata is withheld).
/// Cached per set of authenticated pubkeys in the store's
/// global group cache (cache_grupos.dart): the returned sets
/// are shared between requests and must not be mutated.
({Set<String> mensajes, Set<String> metadatos}) gruposOcultos(
    Sesion sesion, Set<String> autenticados) {
  final clave = (autenticados.toList()..sort()).join('\u0000');
  final cache = sesion.cacheGruposGlobal.ocultos;
  // tocar = reciente (LRU) / touching marks it recent (LRU)
  final guardado = cache[clave];
  if (guardado != null) return guardado;
  final ids = <String>{
    for (final f in sesion.almacen.db
        .select('SELECT DISTINCT t.value AS v FROM event_tags t '
            'JOIN events e ON e.id = t.event_id '
            "WHERE e.kind = 9007 AND t.name = 'h'"))
      f['v'] as String,
    for (final f in sesion.almacen.db
        .select('SELECT DISTINCT t.value AS v FROM event_tags t '
            'JOIN events e ON e.id = t.event_id '
            "WHERE e.kind = 39000 AND t.name = 'd'"))
      f['v'] as String,
  };
  final mensajes = <String>{};
  final metadatos = <String>{};
  for (final id in ids) {
    final estado = estadoGrupo(sesion, id);
    if (estado == null) continue;
    if (autenticados.any(estado.miembros.contains)) continue;
    if (estado.privado) mensajes.add(id);
    if (estado.oculto) metadatos.add(id);
  }
  final resultado = (mensajes: mensajes, metadatos: metadatos);
  cache.guardar(clave, resultado);
  return resultado;
}
