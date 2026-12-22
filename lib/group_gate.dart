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
/// an external bench). Now each client only needs
/// the membership test.
bool Function(Set<String> authenticated) groupGate(Session session, Event e) {
  if (e.kind >= 39000 && e.kind <= 39005) {
    final d = groupTagValue(e, 'd');
    if (d == null) return (_) => true;
    final state = groupState(session, d);
    if (state == null || !state.isHidden) return (_) => true;
    final members = state.members;
    return (authenticated) => authenticated.any(members.contains);
  }
  final h = groupTagValue(e, 'h');
  if (h == null) return (_) => true;
  final state = groupState(session, h);
  if (state == null || !state.isPrivate) return (_) => true;
  final members = state.members;
  // The target of a 9000/9001 does receive their own
  // addition/removal.
  final target = (e.kind == 9000 || e.kind == 9001)
      ? groupTagValue(e, 'p')
      : null;
  return (authenticated) =>
      authenticated.any(members.contains) ||
      (target != null && authenticated.contains(target));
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
  final gate = groupGate(session, e);
  // Event encoded once, prefix per subId (broadcast.dart).
  // Event encoded once, prefix per subId (broadcast.dart).
  final texts = EventTexts(e);
  // Only the kind/author candidates (indexes in session.dart);
  // the gate is tested once per candidate connection.
  final gateByConnection = <WsConnection, bool>{};
  for (final sub in session.candidates(e)) {
    final passes = gateByConnection.putIfAbsent(
      sub.ws,
      () => gate(session.authenticated[sub.ws] ?? const <String>{}),
    );
    if (!passes) continue;
    if (sub.filters.any((f) => f.matches(e))) {
      session.sendBytes(sub.ws, texts.bytesFor(sub.subId));
    }
  }
  session.onBroadcast?.call(e);
}
