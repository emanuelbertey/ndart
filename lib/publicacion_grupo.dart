/// Metadata de grupo firmada por el relay: 39000/39001/39002/
/// 39003 (y 39005 pins) reflejando el estado vigente.
///
/// Relay-signed group metadata: kinds 39000/39001/39002/39003
/// (and 39005 for pins) mirroring the group's current state.
/// These addressable events are how clients learn a NIP-29
/// group's metadata, admins, members, supported roles and
/// pinned events without replaying its moderation sequence.
library;

import 'estado_grupo.dart';
import 'evento.dart';
import 'porton_grupo.dart';
import 'sesion.dart';

/// El relay firma 39000/39001/39002/39003 (y 39005 si hay pins o
/// se pide) reflejando el estado vigente.
///
/// Signs and publishes the relay-owned metadata events that
/// mirror [estado], the group's current rebuilt state. Does
/// nothing when the session has no relay identity to sign with.
///
/// With [metadata] (the default) it publishes kind 39000 with
/// the `d` group id, the `name` field (falling back to the id),
/// any `picture`, `banner` and `about` fields present, one tag
/// per flag among `private`, `restricted`, `hidden` and
/// `closed`, and a `supported_kinds` tag when the group declares
/// them; plus kind 39003 listing the roles this relay supports
/// (`admin` and `moderator`, each with a short description).
///
/// With [miembros] (the default) it publishes kind 39001 with
/// one `p` tag per admin — members holding a privileged role,
/// sorted by pubkey, their roles sorted after it — and kind
/// 39002 with one `p` tag per member, sorted by pubkey.
///
/// With [pins] it also publishes kind 39005 carrying the
/// group's pinned-event tags as stored in the state.
///
/// Each event gets a `created_at` strictly greater than the
/// relay's previous event of the same kind, so a same-second
/// republication still wins the addressable-event tie-break
/// instead of leaving a stale list in place. An event is
/// stored first and broadcast to the group only when the store
/// accepts it.
void publicarEstadoGrupo(Sesion sesion, EstadoGrupo estado,
    {bool metadata = true, bool miembros = true, bool pins = false}) {
  final identidad = sesion.identidad;
  if (identidad == null) return;
  Evento firmado(int kind, String content, List<List<String>> tags) {
    // created_at creciente por kind: en el mismo segundo el
    // desempate direccionable por id podría dejar la lista vieja.
    // created_at grows per kind: within the same second, the
    // addressable tie-break by id could keep the old list.
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final filas = sesion.almacen.db.select(
        'SELECT MAX(created_at) AS m FROM events '
        'WHERE pubkey = ? AND kind = ?',
        [identidad.publica, kind]);
    final previo = filas.first['m'] as int?;
    final ts = previo != null && previo >= ahora ? previo + 1 : ahora;
    return Evento.crear(identidad.claves,
        kind: kind, content: content, createdAt: ts, tags: tags);
  }

  void emitir(Evento e) {
    if (sesion.almacen.guardar(e)) difundirGrupo(sesion, e);
  }

  if (metadata) {
    emitir(firmado(39000, '', [
      ['d', estado.id],
      ['name', estado.campos['name'] ?? estado.id],
      if (estado.campos['picture'] != null)
        ['picture', estado.campos['picture']!],
      if (estado.campos['banner'] != null) ['banner', estado.campos['banner']!],
      if (estado.campos['about'] != null) ['about', estado.campos['about']!],
      for (final flag in ['private', 'restricted', 'hidden', 'closed'])
        if (estado.flags.contains(flag)) [flag],
      if (estado.supportedKinds != null)
        [
          'supported_kinds',
          for (final k in estado.supportedKinds!) '$k',
        ],
    ]));
    emitir(firmado(39003, 'roles soportados por este relay', [
      ['d', estado.id],
      ['role', 'admin', 'gestiona grupo, miembros y metadata'],
      ['role', 'moderator', 'solo puede borrar eventos del grupo'],
    ]));
  }
  if (miembros) {
    final admins = [
      for (final entrada in estado.roles.entries)
        if (entrada.value.any(rolesPrivilegiadosGrupo.contains)) entrada,
    ]..sort((a, b) => a.key.compareTo(b.key));
    emitir(firmado(39001, 'admins del grupo ${estado.id}', [
      ['d', estado.id],
      for (final a in admins) ['p', a.key, ...a.value.toList()..sort()],
    ]));
    final lista = estado.miembros.toList()..sort();
    emitir(firmado(39002, 'miembros del grupo ${estado.id}', [
      ['d', estado.id],
      for (final m in lista) ['p', m],
    ]));
  }
  if (pins) {
    emitir(firmado(39005, '', [
      ['d', estado.id],
      ...estado.pins,
    ]));
  }
}
