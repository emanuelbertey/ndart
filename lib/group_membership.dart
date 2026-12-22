/// NIP-29 membership: create-invite (9009), join (9021) and
/// leave (9022). Neither the invite code nor the join/leave
/// request is stored: the canonical sequence is the 9000/9001
/// event the relay itself issues.
library;

import 'ws_connection.dart';

import 'group_cache.dart';
import 'group_state.dart';
import 'event.dart';
import 'group_invites.dart';
import 'group_gate.dart';
import 'group_publication.dart';
import 'group_rebuild.dart';
import 'session.dart';
import 'group_tags.dart';

/// One instance per membership event: the session, connection,
/// event, group id, current group state and the OK reply
/// callback all arrive through the constructor.
class GroupMembershipHandler {
  /// Creates the handler for one membership event.
  GroupMembershipHandler(
    this.session,
    this.ws,
    this.e,
    this._id,
    this._state,
    this._ok,
  );

  /// The session that received the event.
  final Session session;

  /// The WebSocket connection the event arrived on.
  final WsConnection ws;

  /// The membership event being handled (9009, 9021 or 9022).
  final Event e;
  final String _id;
  final GroupState _state;
  final void Function(bool accepted, String reason) _ok;

  GroupState get _current => _state;

  /// Handles a kind 9009 create-invite: admin-only, requires a
  /// `code` tag, and stores only the code's hash bound to the
  /// group; the event is never broadcast.
  void createInvite() {
    if (!_current.isAdmin(e.pubkey)) {
      _ok(
        false,
        'restricted: solo un admin puede crear '
        'invitaciones (NIP-29)',
      );
      return;
    }
    final code = groupTagValue(e, 'code');
    if (code == null || code.isEmpty) {
      _ok(false, 'invalid: create-invite exige tag code (NIP-29)');
      return;
    }
    ensureGroupInvites(session);
    session.store.prepared.executePrepared(
      'INSERT OR IGNORE INTO nip29_invites (grupo, hash) '
      'VALUES (?, ?)',
      [_id, groupInviteHash(_id, code)],
    );
    _ok(true, 'info: invitación creada para $_id');
  }

  /// Handles a kind 9021 join request: open groups accept it
  /// directly, closed groups only with a valid unused invite
  /// code (which is then consumed). On success the relay signs
  /// and stores a kind 9000 put-user event, broadcasts it and
  /// republishes the group state.
  void join() {
    if (_current.members.contains(e.pubkey)) {
      _ok(false, 'duplicate: ya sos miembro de $_id');
      return;
    }
    final code = groupTagValue(e, 'code');
    var withInvite = false;
    if (code != null && code.isNotEmpty) {
      ensureGroupInvites(session);
      final rows = session.store.prepared.selectPrepared(
        'SELECT usado FROM nip29_invites '
        'WHERE grupo = ? AND hash = ?',
        [_id, groupInviteHash(_id, code)],
      );
      withInvite = rows.isNotEmpty && rows.first['usado'] == 0;
      if (!withInvite) {
        _ok(
          false,
          'restricted: código de invitación inválido o '
          'ya usado (NIP-29)',
        );
        return;
      }
    }
    if (_current.isClosed && !withInvite) {
      _ok(
        false,
        'restricted: grupo cerrado, join ignorado sin '
        'código de invitación (NIP-29)',
      );
      return;
    }
    if (session.identity == null) {
      _ok(
        false,
        'restricted: relay sin identidad no puede '
        'aceptar joins (NIP-29)',
      );
      return;
    }
    if (withInvite) {
      session.store.prepared.executePrepared(
        'UPDATE nip29_invites SET usado = 1 '
        'WHERE grupo = ? AND hash = ?',
        [_id, groupInviteHash(_id, code!)],
      );
    }
    final joinEvent = Event.create(
      session.identity!.keys,
      kind: 9000,
      content: 'join aceptado por el relay',
      tags: [
        ['h', _id],
        ['p', e.pubkey],
      ],
    );
    session.store.save(joinEvent);
    invalidateGroupCache(session, _id);
    _ok(true, 'info: bienvenido a $_id');
    broadcastGroup(session, joinEvent);
    publishGroupState(session, groupState(session, _id)!, metadata: false);
  }

  /// Handles a kind 9022 leave request from a current member:
  /// the relay signs and stores a kind 9001 remove-user event,
  /// broadcasts it and republishes the group state.
  void leave() {
    if (!_current.members.contains(e.pubkey)) {
      _ok(false, 'duplicate: no sos miembro de $_id');
      return;
    }
    if (session.identity == null) {
      _ok(
        false,
        'restricted: relay sin identidad no puede '
        'procesar leaves (NIP-29)',
      );
      return;
    }
    final leaveEvent = Event.create(
      session.identity!.keys,
      kind: 9001,
      content: 'leave procesado por el relay',
      tags: [
        ['h', _id],
        ['p', e.pubkey],
      ],
    );
    session.store.save(leaveEvent);
    invalidateGroupCache(session, _id);
    _ok(true, 'info: saliste de $_id');
    broadcastGroup(session, leaveEvent);
    final current = groupState(session, _id);
    if (current != null) {
      publishGroupState(session, current, metadata: false);
    }
  }
}
