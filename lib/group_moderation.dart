/// NIP-29 group moderation and membership: create-group,
/// put/remove user, edit-metadata, delete-event/group,
/// invites, pins and join/leave. The canonical sequence
/// that gets stored is the moderation one (9000/9001/9002/
/// 9005/9007/9010); 9009 and 9021/9022 are neither stored
/// nor broadcast in the clear.
library;

import 'ws_connection.dart';

import 'group_cache.dart';
import 'group_state.dart';
import 'event.dart';
import 'group_invites.dart';
import 'group_membership.dart';
import 'group_gate.dart';
import 'group_publication.dart';
import 'group_rebuild.dart';
import 'session.dart';
import 'group_tags.dart';
import 'group_validation.dart';

/// Whether [e] is a special NIP-29 group event, that is,
/// its kind is between 9000 and 9022 inclusive. Such events
/// are handled by [GroupModerationHandler] instead of the
/// regular store-and-broadcast path.
bool isSpecialGroupEvent(Event e) => e.kind >= 9000 && e.kind <= 9022;

/// Handles one special group event (kinds 9000-9022) and
/// always answers with an OK reply. One instance per event:
/// the session, connection and event arrive through the
/// constructor. Every such event must carry exactly one
/// `h` tag with the group id; only kind 9007 may name a
/// group that does not exist yet.
class GroupModerationHandler {
  /// Creates the handler for one special group event.
  GroupModerationHandler(this.session, this.ws, this.e);

  /// The session that received the event.
  final Session session;

  /// The WebSocket connection the event arrived on.
  final WsConnection ws;

  /// The special group event being handled (9000-9022).
  final Event e;

  late final String _id;
  GroupState? _state;

  /// Current state (already checked to exist, except on 9007).
  GroupState get _current => _state!;

  void _ok(bool accepted, String reason) =>
      session.send(ws, ['OK', e.id, accepted, reason]);

  /// Handles the event: returns true when it consumed it
  /// (always answering OK, accepted or rejected with the
  /// reason), and false when [e] is not a special group
  /// event at all, so the caller keeps processing it.
  bool handle() {
    if (!isSpecialGroupEvent(e)) return false;
    final hs = groupTags(e, 'h');
    if (hs.length != 1 ||
        hs.single.length < 2 ||
        hs.single[1].isEmpty ||
        hs.single[1].length > 256) {
      _ok(
        false,
        'invalid: evento de grupo exige exactamente un tag h '
        'con el id del grupo (NIP-29)',
      );
      return true;
    }
    _id = hs.single[1];
    _state = groupState(session, _id);
    if (e.kind == 9007) {
      _createGroup();
      return true;
    }
    if (_state == null) {
      _ok(false, 'invalid: grupo $_id no existe en este relay (NIP-29)');
      return true;
    }
    final previousReason =
        invalidGroupPreviousReason(session, e) ?? invalidLateGroupReason(e);
    if (previousReason != null) {
      _ok(false, previousReason);
      return true;
    }
    switch (e.kind) {
      case 9000:
        _putUser();
      case 9001:
        _removeUser();
      case 9002:
        _editMetadata();
      case 9005:
        _deleteEvent();
      case 9008:
        _deleteGroup();
      case 9009:
        _membership().createInvite();
      case 9010:
        _updatePinList();
      case 9021:
        _membership().join();
      case 9022:
        _membership().leave();
      default:
        _ok(
          false,
          'unsupported: kind ${e.kind} de moderación NIP-29 '
          'no definido en la spec',
        );
    }
    return true;
  }

  GroupMembershipHandler _membership() =>
      GroupMembershipHandler(session, ws, e, _id, _state!, _ok);

  /// Kind 9007 create-group: whoever signs it becomes
  /// member and admin. The relay needs its own identity to
  /// sign the group metadata it republishes.
  void _createGroup() {
    if (_state != null) {
      _ok(false, 'duplicate: el grupo $_id ya existe en este relay');
      return;
    }
    if (session.identity == null) {
      _ok(
        false,
        'restricted: relay sin identidad no puede firmar '
        'metadata de grupo (NIP-29)',
      );
      return;
    }
    final reason = invalidGroupMetadataReason(e) ?? invalidLateGroupReason(e);
    if (reason != null) {
      _ok(false, reason);
      return;
    }
    if (!session.store.save(e)) {
      _ok(false, 'duplicate: ya estaba');
      return;
    }
    invalidateGroupCache(session, _id);
    final created = groupState(session, _id)!;
    _ok(true, 'info: grupo $_id creado, sos admin');
    broadcastGroup(session, e);
    publishGroupState(session, created);
    return;
  }

  void _saveAndBroadcast({
    bool metadata = false,
    bool members = false,
    bool pins = false,
    String info = '',
  }) {
    if (!session.store.save(e)) {
      _ok(false, 'duplicate: ya estaba');
      return;
    }
    invalidateGroupCache(session, _id);
    final current = groupState(session, _id);
    _ok(true, info);
    broadcastGroup(session, e);
    if (current != null && (metadata || members || pins)) {
      publishGroupState(
        session,
        current,
        metadata: metadata,
        members: members,
        pins: pins,
      );
    }
  }

  /// Kind 9000 put-user: an admin adds a member, with
  /// optional roles in the `p` tag.
  void _putUser() {
    if (!_current.isAdmin(e.pubkey)) {
      _ok(
        false,
        'restricted: solo un admin puede agregar '
        'miembros (NIP-29)',
      );
      return;
    }
    final p = groupTags(e, 'p');
    if (p.length != 1 ||
        p.single.length < 2 ||
        !RegExp(groupHex64).hasMatch(p.single[1])) {
      _ok(
        false,
        'invalid: put-user exige un tag p con pubkey '
        'hex64 y roles opcionales (NIP-29)',
      );
      return;
    }
    _saveAndBroadcast(members: true);
  }

  /// Kind 9001 remove-user: an admin removes a member.
  void _removeUser() {
    if (!_current.isAdmin(e.pubkey)) {
      _ok(
        false,
        'restricted: solo un admin puede quitar '
        'miembros (NIP-29)',
      );
      return;
    }
    final p = groupTags(e, 'p');
    if (p.length != 1 ||
        p.single.length < 2 ||
        !RegExp(groupHex64).hasMatch(p.single[1])) {
      _ok(
        false,
        'invalid: remove-user exige un tag p con pubkey '
        'hex64 (NIP-29)',
      );
      return;
    }
    _saveAndBroadcast(members: true);
  }

  /// Kind 9002 edit-metadata: admin-only, and it carries
  /// the complete new metadata state, not a diff.
  void _editMetadata() {
    if (!_current.isAdmin(e.pubkey)) {
      _ok(
        false,
        'restricted: solo un admin puede editar la '
        'metadata del grupo (NIP-29)',
      );
      return;
    }
    final reason = invalidGroupMetadataReason(e);
    if (reason != null) {
      _ok(false, reason);
      return;
    }
    _saveAndBroadcast(metadata: true);
  }

  /// Kind 9005 delete-event: an admin or moderator deletes
  /// one event from the group; the relay's own group state
  /// events (39000-39005) cannot be deleted this way.
  void _deleteEvent() {
    if (!_current.isModerator(e.pubkey)) {
      _ok(
        false,
        'restricted: solo admin/moderator puede borrar '
        'eventos del grupo (NIP-29)',
      );
      return;
    }
    final targets = groupTags(e, 'e');
    if (targets.length != 1 ||
        targets.single.length < 2 ||
        !RegExp(groupHex64).hasMatch(targets.single[1])) {
      _ok(
        false,
        'invalid: delete-event exige un tag e con id '
        'hex64 (NIP-29)',
      );
      return;
    }
    final targetId = targets.single[1];
    final rows = session.store.prepared.selectPrepared(
      'SELECT * FROM events WHERE id = ?',
      [targetId],
    );
    if (rows.isEmpty) {
      _ok(false, 'invalid: evento a borrar no existe acá (NIP-29)');
      return;
    }
    final target = groupEventFromRow(rows.first);
    if (groupTagValue(target, 'h') != _id ||
        (target.kind >= 39000 && target.kind <= 39005)) {
      _ok(
        false,
        'invalid: el evento no pertenece a este grupo '
        '(NIP-29)',
      );
      return;
    }
    final prepared = session.store.prepared;
    prepared.executePrepared(
      'INSERT OR IGNORE INTO borrados_id (id, pubkey) VALUES (?, ?)',
      [targetId, target.pubkey],
    );
    prepared.executePrepared('DELETE FROM event_tags WHERE event_id = ?', [
      targetId,
    ]);
    prepared.executePrepared('DELETE FROM events WHERE id = ?', [targetId]);
    _saveAndBroadcast(info: 'info: evento borrado del grupo');
  }

  /// Kind 9008 delete-group: admin-only; purges the group
  /// history, its published state and its invite codes.
  void _deleteGroup() {
    if (!_current.isAdmin(e.pubkey)) {
      _ok(
        false,
        'restricted: solo un admin puede borrar el '
        'grupo (NIP-29)',
      );
      return;
    }
    _ok(true, 'info: grupo $_id borrado');
    broadcastGroup(session, e);
    final prepared = session.store.prepared;
    final ids = prepared.selectPrepared(
      'SELECT id FROM events WHERE id IN (SELECT event_id FROM '
      "event_tags WHERE name = 'h' AND value = ?) UNION "
      'SELECT id FROM events WHERE kind BETWEEN 39000 AND 39005 '
      'AND id IN (SELECT event_id FROM event_tags '
      "WHERE name = 'd' AND value = ?)",
      [_id, _id],
    );
    for (final f in ids) {
      prepared.executePrepared('DELETE FROM event_tags WHERE event_id = ?', [
        f['id'],
      ]);
      prepared.executePrepared('DELETE FROM events WHERE id = ?', [f['id']]);
    }
    ensureGroupInvites(session);
    prepared.executePrepared('DELETE FROM nip29_invites WHERE grupo = ?', [
      _id,
    ]);
    invalidateGroupCache(session, _id);
  }

  /// Kind 9010 update-pin-list: admin-only; pins are `e`
  /// tags with event ids and `a` tags with addressable
  /// coordinates.
  void _updatePinList() {
    if (!_current.isAdmin(e.pubkey)) {
      _ok(
        false,
        'restricted: solo un admin puede fijar eventos '
        '(NIP-29)',
      );
      return;
    }
    for (final t in e.tags) {
      if (t.isEmpty) continue;
      if (t[0] == 'e' && (t.length < 2 || !RegExp(groupHex64).hasMatch(t[1]))) {
        _ok(false, 'invalid: pin e no es id hex64 (NIP-29)');
        return;
      }
      if (t[0] == 'a' &&
          (t.length < 2 ||
              !RegExp(r'^\d+:[0-9a-f]{64}:.*$', dotAll: true).hasMatch(t[1]))) {
        _ok(false, 'invalid: pin a no es coordenada (NIP-29)');
        return;
      }
    }
    _saveAndBroadcast(pins: true);
  }
}

/// Handles a NIP-29 moderation, join or leave event.
/// Returns true when it consumed the event (always
/// answering OK); false when it is not a special group
/// event and the regular path should keep processing it.
bool handleGroupEvent(Session session, WsConnection ws, Event e) =>
    GroupModerationHandler(session, ws, e).handle();
