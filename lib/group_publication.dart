/// Relay-signed group metadata: kinds 39000/39001/39002/39003
/// (and 39005 for pins) mirroring the group's current state.
/// These addressable events are how clients learn a NIP-29
/// group's metadata, admins, members, supported roles and
/// pinned events without replaying its moderation sequence.
library;

import 'group_state.dart';
import 'event.dart';
import 'group_gate.dart';
import 'session.dart';

/// Signs and publishes the relay-owned metadata events that
/// mirror [state], the group's current rebuilt state. Does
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
/// With [members] (the default) it publishes kind 39001 with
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
void publishGroupState(
  Session session,
  GroupState state, {
  bool metadata = true,
  bool members = true,
  bool pins = false,
}) {
  final identity = session.identity;
  if (identity == null) return;
  Event signed(int kind, String content, List<List<String>> tags) {
    // created_at grows per kind: within the same second, the
    // addressable tie-break by id could keep the old list.
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final rows = session.store.prepared.selectPrepared(
      'SELECT MAX(created_at) AS m FROM events '
      'WHERE pubkey = ? AND kind = ?',
      [identity.publicKey, kind],
    );
    final previous = rows.first['m'] as int?;
    final ts = previous != null && previous >= now ? previous + 1 : now;
    return Event.create(
      identity.keys,
      kind: kind,
      content: content,
      createdAt: ts,
      tags: tags,
    );
  }

  void emit(Event e) {
    if (session.store.save(e)) broadcastGroup(session, e);
  }

  if (metadata) {
    emit(
      signed(39000, '', [
        ['d', state.id],
        ['name', state.fields['name'] ?? state.id],
        if (state.fields['picture'] != null)
          ['picture', state.fields['picture']!],
        if (state.fields['banner'] != null) ['banner', state.fields['banner']!],
        if (state.fields['about'] != null) ['about', state.fields['about']!],
        for (final flag in ['private', 'restricted', 'hidden', 'closed'])
          if (state.flags.contains(flag)) [flag],
        if (state.supportedKinds != null)
          ['supported_kinds', for (final k in state.supportedKinds!) '$k'],
      ]),
    );
    emit(
      signed(39003, 'roles soportados por este relay', [
        ['d', state.id],
        ['role', 'admin', 'gestiona grupo, miembros y metadata'],
        ['role', 'moderator', 'solo puede borrar eventos del grupo'],
      ]),
    );
  }
  if (members) {
    final admins = [
      for (final entry in state.roles.entries)
        if (entry.value.any(groupPrivilegedRoles.contains)) entry,
    ]..sort((a, b) => a.key.compareTo(b.key));
    emit(
      signed(39001, 'admins del grupo ${state.id}', [
        ['d', state.id],
        for (final a in admins) ['p', a.key, ...a.value.toList()..sort()],
      ]),
    );
    final list = state.members.toList()..sort();
    emit(
      signed(39002, 'miembros del grupo ${state.id}', [
        ['d', state.id],
        for (final m in list) ['p', m],
      ]),
    );
  }
  if (pins) {
    emit(
      signed(39005, '', [
        ['d', state.id],
        ...state.pins,
      ]),
    );
  }
}
