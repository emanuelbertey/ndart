/// Reconstrucción del estado de un grupo NIP-29 desde los
/// eventos guardados (secuencia de moderación + metadata
/// firmada por este relay), con cache LRU global del almacén.
library;

import 'estado_grupo.dart';
import 'sesion.dart';
import 'tags_grupo.dart';

/// Estado reconstruido del grupo [id], o null si no es un grupo
/// gestionado en este relay.
EstadoGrupo? estadoGrupo(Sesion sesion, String id) {
  final estados = sesion.cacheGruposGlobal.estados;
  if (estados.containsKey(id)) {
    return estados[id] as EstadoGrupo?; // tocar = reciente (LRU)
  }
  final estado = reconstruirGrupo(sesion, id);
  estados.guardar(id, estado);
  return estado;
}

EstadoGrupo? reconstruirGrupo(Sesion sesion, String id) {
  final db = sesion.almacen.db;
  final estado = EstadoGrupo(id);
  // Migración/fork: metadata 39000 firmada por este relay sin
  // secuencia de moderación local también define el grupo.
  final identidad = sesion.identidad;
  if (identidad != null) {
    final metas = db.select(
        'SELECT * FROM events WHERE kind IN (39000, 39001, 39002) '
        'AND pubkey = ? AND id IN (SELECT event_id FROM event_tags '
        "WHERE name = 'd' AND value = ?) ORDER BY kind",
        [identidad.publica, id]);
    for (final f in metas) {
      final e = eventoGrupoDesdeFila(f);
      if (e.kind == 39000) {
        estado.existe = true;
        aplicarMetadataGrupo(estado, e);
      } else if (e.kind == 39001) {
        for (final t in tagsDeGrupo(e, 'p')) {
          if (t.length >= 2) {
            estado.miembros.add(t[1]);
            estado.roles[t[1]] = t.sublist(2).toSet();
          }
        }
      } else {
        for (final t in tagsDeGrupo(e, 'p')) {
          if (t.length >= 2) estado.miembros.add(t[1]);
        }
      }
    }
  }
  final filas = db.select(
      'SELECT * FROM events WHERE kind IN '
      '(9000, 9001, 9002, 9005, 9007, 9010) AND id IN '
      '(SELECT event_id FROM event_tags WHERE name = ? AND value = ?) '
      'ORDER BY rowid ASC',
      ['h', id]);
  for (final f in filas) {
    final e = eventoGrupoDesdeFila(f);
    switch (e.kind) {
      case 9007:
        estado.existe = true;
        estado.miembros.add(e.pubkey);
        estado.roles[e.pubkey] = {'admin'};
        if (e.tags.any(
            (t) => camposGrupo.contains(t[0]) || flagsGrupo.contains(t[0]))) {
          aplicarMetadataGrupo(estado, e);
        }
      case 9000:
        final p = tagsDeGrupo(e, 'p');
        if (p.isNotEmpty && p.first.length >= 2) {
          final quien = p.first[1];
          estado.miembros.add(quien);
          if (p.first.length > 2) {
            estado.roles[quien] = p.first.sublist(2).toSet();
          }
        }
      case 9001:
        final p = tagsDeGrupo(e, 'p');
        if (p.isNotEmpty && p.first.length >= 2) {
          estado.miembros.remove(p.first[1]);
          estado.roles.remove(p.first[1]);
        }
      case 9002:
        aplicarMetadataGrupo(estado, e);
      case 9010:
        estado.pins
          ..clear()
          ..addAll([
            for (final t in e.tags)
              if (t.length >= 2 && (t[0] == 'e' || t[0] == 'a')) [t[0], t[1]],
          ]);
    }
  }
  return estado.existe ? estado : null;
}
