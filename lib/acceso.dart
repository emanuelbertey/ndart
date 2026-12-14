/// NIP-43 Relay Access: el relay firma con su identidad la lista
/// de miembros (13534), alta (8000), baja (8001), roles (33534) e
/// invitaciones efímeras (28935), todos con tag `-` (NIP-70).
library;

import 'difusion.dart';
import 'evento.dart';
import 'sesion.dart';

Evento? _firmado(Sesion sesion, int kind, List<List<String>> tags) {
  final identidad = sesion.identidad;
  if (identidad == null) return null;
  // Reemplazable/direccionable en el mismo segundo: sin created_at
  // creciente el desempate por id puede dejar la lista vieja.
  final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final filas = sesion.almacen.db.select(
      'SELECT MAX(created_at) AS m FROM events '
      'WHERE pubkey = ? AND kind = ?',
      [identidad.publica, kind]);
  final previo = filas.first['m'] as int?;
  final ts = previo != null && previo >= ahora ? previo + 1 : ahora;
  final e = Evento.crear(identidad.claves,
      kind: kind,
      content: '',
      createdAt: ts,
      tags: [
        ['-'],
        ...tags
      ]);
  sesion.almacen.guardar(e);
  _difundir(sesion, e);
  return e;
}

void _difundir(Sesion sesion, Evento e) {
  // Evento codificado una vez y prefijo por subId (difusion.dart):
  // la lista 13534 crece con los miembros y re-codificarla por
  // subId distinto cobraba O(miembros × subIds) por alta/baja.
  final textos = TextosEvento(e);
  // Solo las candidatas por kind/autor (índices en sesion.dart): no se
  // prueba cada suscripción viva contra cada evento firmado.
  for (final sub in sesion.candidatas(e)) {
    if (sub.filtros.any((f) => f.coincide(e))) {
      final (texto, bytes) = textos.para(sub.subId);
      sesion.enviarTexto(sub.ws, texto, bytesUtf8: bytes);
    }
  }
}

/// Republicar la lista 13534 vigente (reemplazable).
void publicarMiembros(Sesion sesion) => _firmado(sesion, 13534, [
      for (final (pubkey, rol) in sesion.gestion.miembros())
        ['member', pubkey, if (rol != null) rol],
    ]);

void publicarAlta(Sesion sesion, String pubkey) {
  _firmado(sesion, 8000, [
    ['p', pubkey]
  ]);
  publicarMiembros(sesion);
}

void publicarBaja(Sesion sesion, String pubkey) {
  _firmado(sesion, 8001, [
    ['p', pubkey]
  ]);
  publicarMiembros(sesion);
}

void publicarRol(Sesion sesion, String id, String? label, String? descripcion,
        int? color, int? orden) =>
    _firmado(sesion, 33534, [
      ['d', id],
      if (label != null) ['label', label],
      if (descripcion != null) ['description', descripcion],
      if (color != null) ['color', '$color'],
      if (orden != null) ['order', '$orden'],
    ]);

/// Invitación efímera 28935 firmada por el relay (no se guarda).
Evento? invitacion(Sesion sesion, String claim) {
  final identidad = sesion.identidad;
  if (identidad == null) return null;
  return Evento.crear(identidad.claves, kind: 28935, content: '', tags: [
    ['-'],
    ['claim', claim],
  ]);
}
