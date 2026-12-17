/// Read gate and live broadcast for NIP-29 groups.
library;

import 'conexion_ws.dart';

import 'broadcast.dart';
import 'event.dart';
import 'reconstruccion_grupo.dart';
import 'sesion.dart';
import 'group_tags.dart';

/// Live broadcast gate: a private group goes only to
/// authenticated members (the target of a 9000/9001 still
/// receives their own addition/removal), and hidden metadata
/// only to members.
///
/// The gate is resolved once per event and returns a test over
/// the authenticated set: `canReadGroup` used to run per
/// connected client, re-scanning the event tags and touching
/// the state LRU on every call — O(clients × tags) on the main
/// thread even for non-group events (kind 1 with 2,000 tags
/// and 100 clients: ~2.9 ms/event in the gate alone,
/// banco/bench_porton_grupo.dart). Now each client only needs
/// the membership test.
bool Function(Set<String> authenticated) groupGate(Sesion sesion, Event e) {
  if (e.kind >= 39000 && e.kind <= 39005) {
    final d = groupTagValue(e, 'd');
    if (d == null) return (_) => true;
    final estado = estadoGrupo(sesion, d);
    if (estado == null || !estado.isHidden) return (_) => true;
    final members = estado.members;
    return (aut) => aut.any(members.contains);
  }
  final h = groupTagValue(e, 'h');
  if (h == null) return (_) => true;
  final estado = estadoGrupo(sesion, h);
  if (estado == null || !estado.isPrivate) return (_) => true;
  final members = estado.members;
  // The target of a 9000/9001 does receive their own
  // addition/removal.
  final destinatario =
      (e.kind == 9000 || e.kind == 9001) ? groupTagValue(e, 'p') : null;
  return (aut) =>
      aut.any(members.contains) ||
      (destinatario != null && aut.contains(destinatario));
}

/// Whether a connection authenticated as [authenticated] may
/// read event [e] under the NIP-29 group gate (see
/// [groupGate]). Convenience wrapper for a single check;
/// the broadcast path resolves the gate once per event
/// instead.
bool canReadGroup(Sesion sesion, Event e, Set<String> authenticated) =>
    groupGate(sesion, e)(authenticated);

/// Broadcasts group event [e] live to every subscription that
/// matches it and passes the NIP-29 gate.
///
/// The event is encoded once and the gate is tested once per
/// candidate connection, so a private or hidden group never
/// leaks to unauthenticated or non-member clients.
void broadcastGroup(Sesion sesion, Event e) {
  final porton = groupGate(sesion, e);
  // Event encoded once, prefix per subId (broadcast.dart).
  // Event encoded once, prefix per subId (broadcast.dart).
  final textos = EventTexts(e);
  // Only the kind/author candidates (indexes in sesion.dart);
  // the gate is tested once per candidate connection.
  final pasaPorton = <ConexionWs, bool>{};
  for (final sub in sesion.candidatas(e)) {
    final pasa = pasaPorton.putIfAbsent(
        sub.ws, () => porton(sesion.autenticados[sub.ws] ?? const <String>{}));
    if (!pasa) continue;
    if (sub.filtros.any((f) => f.matches(e))) {
      sesion.enviarBytes(sub.ws, textos.bytesFor(sub.subId));
    }
  }
}
