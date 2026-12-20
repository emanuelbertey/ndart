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

import 'broadcast.dart';
import 'event.dart';
import 'session.dart';

// Signs an access event with the relay identity, stores it,
// and broadcasts it to matching live subscriptions. Returns
// `null` when there is no relay identity. The `created_at`
// is forced past the previous event of the same kind, so a
// replaceable or addressable update issued in the same
// second always wins over the version it replaces.
Event? _signed(Session session, int kind, List<List<String>> tags) {
  final identity = session.identity;
  if (identity == null) return null;
  // Replaceable/addressable in the same second: without a
  // growing created_at the id tiebreak could keep the old list.
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final rows = session.store.prepared.selectPrepared(
      'SELECT MAX(created_at) AS m FROM events '
      'WHERE pubkey = ? AND kind = ?',
      [identity.publicKey, kind]);
  final previous = rows.first['m'] as int?;
  final ts = previous != null && previous >= now ? previous + 1 : now;
  final e = Event.create(identity.keys,
      kind: kind,
      content: '',
      createdAt: ts,
      tags: [
        ['-'],
        ...tags
      ]);
  session.store.save(e);
  _broadcast(session, e);
  return e;
}

// Broadcasts a freshly signed access event to the live
// subscriptions whose filters match it.
void _broadcast(Session session, Event e) {
  // Event encoded once, prefix per subId (broadcast.dart): the
  // 13534 list grows with the members and re-encoding it per
  // distinct subId cost O(members x subIds) per join/leave.
  final texts = EventTexts(e);
  // Only the candidates by kind/author (indexes in session.dart):
  // not every live subscription is tested against each signed event.
  for (final sub in session.candidates(e)) {
    if (sub.filters.any((f) => f.matches(e))) {
      session.sendBytes(sub.ws, texts.bytesFor(sub.subId));
    }
  }
  session.onBroadcast?.call(e);
}

/// Republishes the current member list as a replaceable
/// kind 13534 event, one `member` tag per member, with the
/// member's role id as the third tag element when it has one.
void publishMembers(Session session) => _signed(session, 13534, [
      for (final (pubkey, role) in session.management.members())
        ['member', pubkey, if (role != null) role],
    ]);

/// Announces that [pubkey] was added as a member: publishes
/// a kind 8000 event tagging the new member, then refreshes
/// the kind 13534 member list.
void publishJoin(Session session, String pubkey) {
  _signed(session, 8000, [
    ['p', pubkey]
  ]);
  publishMembers(session);
}

/// Announces that [pubkey] was removed as a member:
/// publishes a kind 8001 event tagging the former member,
/// then refreshes the kind 13534 member list.
void publishLeave(Session session, String pubkey) {
  _signed(session, 8001, [
    ['p', pubkey]
  ]);
  publishMembers(session);
}

/// Publishes (or updates) the addressable kind 33534
/// definition of the role identified by [id]. Optional
/// fields are only emitted as tags when non-null: [label]
/// and [description] as `label` and `description`, [color]
/// as a decimal `color` tag, and [order] as an `order` tag
/// that sorts roles for display.
void publishRole(Session session, String id, String? label, String? description,
        int? color, int? order) =>
    _signed(session, 33534, [
      ['d', id],
      if (label != null) ['label', label],
      if (description != null) ['description', description],
      if (color != null) ['color', '$color'],
      if (order != null) ['order', '$order'],
    ]);

/// Builds an ephemeral kind 28935 invite event signed by
/// the relay, carrying [claim] as its `claim` tag. The
/// event is returned to the caller for delivery to the
/// requesting connection only; it is not stored. Returns
/// `null` when there is no relay identity.
Event? invite(Session session, String claim) {
  final identity = session.identity;
  if (identity == null) return null;
  return Event.create(identity.keys, kind: 28935, content: '', tags: [
    ['-'],
    ['claim', claim],
  ]);
}
