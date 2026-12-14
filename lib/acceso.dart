/// NIP-43 Relay Access: el relay firma con su identidad la lista
/// de miembros (13534), alta (8000), baja (8001), roles (33534) e
/// invitaciones efímeras (28935), todos con tag `-` (NIP-70).
///
/// NIP-43 relay access metadata, signed by the relay itself.
///
/// When access control is enabled, the relay publishes its
/// membership state as ordinary events authored by the relay
/// identity: the replaceable member list (kind 13534), a
/// member-added notice (kind 8000), a member-removed notice
/// (kind 8001), addressable role definitions (kind 33534),
/// and ephemeral invite events (kind 28935). Every one of
/// them carries the NIP-70 `-` tag, which marks the event as
/// protected: clients must not re-publish it to other relays.
///
/// All functions here are no-ops (or return `null`) when the
/// session has no relay identity configured, so callers do
/// not need to check first.
library;

import 'difusion.dart';
import 'evento.dart';
import 'sesion.dart';

// Signs an access event with the relay identity, stores it,
// and broadcasts it to matching live subscriptions. Returns
// `null` when there is no relay identity. The `created_at`
// is forced past the previous event of the same kind, so a
// replaceable or addressable update issued in the same
// second always wins over the version it replaces.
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

// Broadcasts a freshly signed access event to the live
// subscriptions whose filters match it.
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

/// Republishes the current member list as a replaceable
/// kind 13534 event, one `member` tag per member, with the
/// member's role id as the third tag element when it has one.
///
/// Republicar la lista 13534 vigente (reemplazable).
void publicarMiembros(Sesion sesion) => _firmado(sesion, 13534, [
      for (final (pubkey, rol) in sesion.gestion.miembros())
        ['member', pubkey, if (rol != null) rol],
    ]);

/// Announces that [pubkey] was added as a member: publishes
/// a kind 8000 event tagging the new member, then refreshes
/// the kind 13534 member list.
void publicarAlta(Sesion sesion, String pubkey) {
  _firmado(sesion, 8000, [
    ['p', pubkey]
  ]);
  publicarMiembros(sesion);
}

/// Announces that [pubkey] was removed as a member:
/// publishes a kind 8001 event tagging the former member,
/// then refreshes the kind 13534 member list.
void publicarBaja(Sesion sesion, String pubkey) {
  _firmado(sesion, 8001, [
    ['p', pubkey]
  ]);
  publicarMiembros(sesion);
}

/// Publishes (or updates) the addressable kind 33534
/// definition of the role identified by [id]. Optional
/// fields are only emitted as tags when non-null: [label]
/// and [descripcion] as `label` and `description`, [color]
/// as a decimal `color` tag, and [orden] as an `order` tag
/// that sorts roles for display.
void publicarRol(Sesion sesion, String id, String? label, String? descripcion,
        int? color, int? orden) =>
    _firmado(sesion, 33534, [
      ['d', id],
      if (label != null) ['label', label],
      if (descripcion != null) ['description', descripcion],
      if (color != null) ['color', '$color'],
      if (orden != null) ['order', '$orden'],
    ]);

/// Builds an ephemeral kind 28935 invite event signed by
/// the relay, carrying [claim] as its `claim` tag. The
/// event is returned to the caller for delivery to the
/// requesting connection only; it is not stored. Returns
/// `null` when there is no relay identity.
///
/// Invitación efímera 28935 firmada por el relay (no se guarda).
Evento? invitacion(Sesion sesion, String claim) {
  final identidad = sesion.identidad;
  if (identidad == null) return null;
  return Evento.crear(identidad.claves, kind: 28935, content: '', tags: [
    ['-'],
    ['claim', claim],
  ]);
}
