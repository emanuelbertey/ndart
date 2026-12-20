/// Read gate and live broadcast for NIP-29 groups.
library;

import 'ws_connection.dart';

import 'broadcast.dart';
import 'event.dart';
import 'group_rebuild.dart';
import 'session.dart';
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
bool Function(Set<String> authenticated) groupGate(Session session, Event e) {
  if (e.kind >= 39000 && e.kind <= 39005) {
    final d = groupTagValue(e, 'd');
    if (d == null) return (_) => true;
    final estado = groupState(session, d);
    if (estado == null || !estado.isHidden) return (_) => true;
    final members = estado.members;
    return (aut) => aut.any(members.contains);
  }
  final h = groupTagValue(e, 'h');
  if (h == null) return (_) => true;
  final estado = groupState(session, h);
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
bool canReadGroup(Session session, Event e, Set<String> authenticated) =>
    groupGate(session, e)(authenticated);

/// Broadcasts group event [e] live to every subscription that
/// matches it and passes the NIP-29 gate.
///
/// The event is encoded once and the gate is tested once per
/// candidate connection, so a private or hidden group never
/// leaks to unauthenticated or non-member clients.
void broadcastGroup(Session session, Event e) {
  final porton = groupGate(session, e);
  // Event encoded once, prefix per subId (broadcast.dart).
  // Event encoded once, prefix per subId (broadcast.dart).
  final textos = EventTexts(e);
  // Only the kind/author candidates (indexes in session.dart);
  // the gate is tested once per candidate connection.
  final pasaPorton = <WsConnection, bool>{};
  for (final sub in session.candidates(e)) {
    final pasa = pasaPorton.putIfAbsent(sub.ws,
        () => porton(session.authenticated[sub.ws] ?? const <String>{}));
    if (!pasa) continue;
    if (sub.filters.any((f) => f.matches(e))) {
      session.sendBytes(sub.ws, textos.bytesFor(sub.subId));
    }
  }
  session.onBroadcast?.call(e);
}
