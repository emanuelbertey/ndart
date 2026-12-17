/// Moderación y membresía NIP-29: create-group, put/remove,
/// edit-metadata, delete-event/group, invitaciones, pins,
/// join/leave. La secuencia canónica que se guarda es la de
/// moderación (9000/9001/9002/9005/9007/9010); 9009 y 9021/9022
/// no se guardan ni se difunden en claro.
///
/// NIP-29 group moderation and membership: create-group,
/// put/remove user, edit-metadata, delete-event/group,
/// invites, pins and join/leave. The canonical sequence
/// that gets stored is the moderation one (9000/9001/9002/
/// 9005/9007/9010); 9009 and 9021/9022 are neither stored
/// nor broadcast in the clear.
library;

import 'conexion_ws.dart';

import 'group_cache.dart';
import 'group_state.dart';
import 'event.dart';
import 'group_invites.dart';
import 'membresia_grupo.dart';
import 'group_gate.dart';
import 'publicacion_grupo.dart';
import 'reconstruccion_grupo.dart';
import 'sesion.dart';
import 'group_tags.dart';
import 'group_validation.dart';

/// Whether [e] is a special NIP-29 group event, that is,
/// its kind is between 9000 and 9022 inclusive. Such events
/// are handled by [ManejadorModeracionGrupo] instead of the
/// regular store-and-broadcast path.
bool esEventoGrupoEspecial(Event e) => e.kind >= 9000 && e.kind <= 9022;

/// Maneja un evento especial de grupo (9000-9022) y siempre
/// responde OK. Una instancia por evento: sesión, conexión y
/// evento entran por constructor.
///
/// Handles one special group event (kinds 9000-9022) and
/// always answers with an OK reply. One instance per event:
/// the session, connection and event arrive through the
/// constructor. Every such event must carry exactly one
/// `h` tag with the group id; only kind 9007 may name a
/// group that does not exist yet.
class ManejadorModeracionGrupo {
  /// Creates the handler for one special group event.
  ManejadorModeracionGrupo(this.sesion, this.ws, this.e);

  /// The session that received the event.
  final Sesion sesion;

  /// The WebSocket connection the event arrived on.
  final ConexionWs ws;

  /// The special group event being handled (9000-9022).
  final Event e;

  late final String _id;
  GroupState? _estado;

  /// Estado vigente (ya chequeado que existe, salvo en 9007).
  GroupState get _vigente => _estado!;

  void _ok(bool aceptado, String motivo) =>
      sesion.enviar(ws, ['OK', e.id, aceptado, motivo]);

  /// true si lo consumió; false si no es evento especial.
  ///
  /// Handles the event: returns true when it consumed it
  /// (always answering OK, accepted or rejected with the
  /// reason), and false when [e] is not a special group
  /// event at all, so the caller keeps processing it.
  bool manejar() {
    if (!esEventoGrupoEspecial(e)) return false;
    final hs = groupTags(e, 'h');
    if (hs.length != 1 ||
        hs.single.length < 2 ||
        hs.single[1].isEmpty ||
        hs.single[1].length > 256) {
      _ok(
          false,
          'invalid: evento de grupo exige exactamente un tag h '
          'con el id del grupo (NIP-29)');
      return true;
    }
    _id = hs.single[1];
    _estado = estadoGrupo(sesion, _id);
    if (e.kind == 9007) {
      _crearGrupo();
      return true;
    }
    if (_estado == null) {
      _ok(false, 'invalid: grupo $_id no existe en este relay (NIP-29)');
      return true;
    }
    final motivoPrevio = invalidGroupPreviousReason(sesion, e) ?? invalidLateGroupReason(e);
    if (motivoPrevio != null) {
      _ok(false, motivoPrevio);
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
        _membresia().crearInvitacion();
      case 9010:
        _updatePinList();
      case 9021:
        _membresia().unirse();
      case 9022:
        _membresia().salir();
      default:
        _ok(
            false,
            'unsupported: kind ${e.kind} de moderación NIP-29 '
            'no definido en la spec');
    }
    return true;
  }

  ManejadorMembresiaGrupo _membresia() =>
      ManejadorMembresiaGrupo(sesion, ws, e, _id, _estado!, _ok);

  /// 9007 create-group: quien lo crea es miembro y admin.
  ///
  /// Kind 9007 create-group: whoever signs it becomes
  /// member and admin. The relay needs its own identity to
  /// sign the group metadata it republishes.
  void _crearGrupo() {
    if (_estado != null) {
      _ok(false, 'duplicate: el grupo $_id ya existe en este relay');
      return;
    }
    if (sesion.identidad == null) {
      _ok(
          false,
          'restricted: relay sin identidad no puede firmar '
          'metadata de grupo (NIP-29)');
      return;
    }
    final motivo = invalidGroupMetadataReason(e) ?? invalidLateGroupReason(e);
    if (motivo != null) {
      _ok(false, motivo);
      return;
    }
    if (!sesion.almacen.save(e)) {
      _ok(false, 'duplicate: ya estaba');
      return;
    }
    invalidateGroupCache(sesion, _id);
    final nuevo = estadoGrupo(sesion, _id)!;
    _ok(true, 'info: grupo $_id creado, sos admin');
    broadcastGroup(sesion, e);
    publicarEstadoGrupo(sesion, nuevo);
    return;
  }

  void _guardarYDifundir(
      {bool metadata = false,
      bool miembros = false,
      bool pins = false,
      String info = ''}) {
    if (!sesion.almacen.save(e)) {
      _ok(false, 'duplicate: ya estaba');
      return;
    }
    invalidateGroupCache(sesion, _id);
    final vigente = estadoGrupo(sesion, _id);
    _ok(true, info);
    broadcastGroup(sesion, e);
    if (vigente != null && (metadata || miembros || pins)) {
      publicarEstadoGrupo(sesion, vigente,
          metadata: metadata, miembros: miembros, pins: pins);
    }
  }

  /// 9000 put-user: un admin agrega miembro con roles.
  ///
  /// Kind 9000 put-user: an admin adds a member, with
  /// optional roles in the `p` tag.
  void _putUser() {
    if (!_vigente.isAdmin(e.pubkey)) {
      _ok(
          false,
          'restricted: solo un admin puede agregar '
          'miembros (NIP-29)');
      return;
    }
    final p = groupTags(e, 'p');
    if (p.length != 1 ||
        p.single.length < 2 ||
        !RegExp(groupHex64).hasMatch(p.single[1])) {
      _ok(
          false,
          'invalid: put-user exige un tag p con pubkey '
          'hex64 y roles opcionales (NIP-29)');
      return;
    }
    _guardarYDifundir(miembros: true);
  }

  /// 9001 remove-user: un admin quita un miembro.
  ///
  /// Kind 9001 remove-user: an admin removes a member.
  void _removeUser() {
    if (!_vigente.isAdmin(e.pubkey)) {
      _ok(
          false,
          'restricted: solo un admin puede quitar '
          'miembros (NIP-29)');
      return;
    }
    final p = groupTags(e, 'p');
    if (p.length != 1 ||
        p.single.length < 2 ||
        !RegExp(groupHex64).hasMatch(p.single[1])) {
      _ok(
          false,
          'invalid: remove-user exige un tag p con pubkey '
          'hex64 (NIP-29)');
      return;
    }
    _guardarYDifundir(miembros: true);
  }

  /// 9002 edit-metadata: estado completo, solo admin.
  ///
  /// Kind 9002 edit-metadata: admin-only, and it carries
  /// the complete new metadata state, not a diff.
  void _editMetadata() {
    if (!_vigente.isAdmin(e.pubkey)) {
      _ok(
          false,
          'restricted: solo un admin puede editar la '
          'metadata del grupo (NIP-29)');
      return;
    }
    final motivo = invalidGroupMetadataReason(e);
    if (motivo != null) {
      _ok(false, motivo);
      return;
    }
    _guardarYDifundir(metadata: true);
  }

  /// 9005 delete-event: admin/moderator borra del grupo.
  ///
  /// Kind 9005 delete-event: an admin or moderator deletes
  /// one event from the group; the relay's own group state
  /// events (39000-39005) cannot be deleted this way.
  void _deleteEvent() {
    if (!_vigente.isModerator(e.pubkey)) {
      _ok(
          false,
          'restricted: solo admin/moderator puede borrar '
          'eventos del grupo (NIP-29)');
      return;
    }
    final objetivos = groupTags(e, 'e');
    if (objetivos.length != 1 ||
        objetivos.single.length < 2 ||
        !RegExp(groupHex64).hasMatch(objetivos.single[1])) {
      _ok(
          false,
          'invalid: delete-event exige un tag e con id '
          'hex64 (NIP-29)');
      return;
    }
    final objetivoId = objetivos.single[1];
    final filas = sesion.almacen.db
        .select('SELECT * FROM events WHERE id = ?', [objetivoId]);
    if (filas.isEmpty) {
      _ok(false, 'invalid: evento a borrar no existe acá (NIP-29)');
      return;
    }
    final objetivo = groupEventFromRow(filas.first);
    if (groupTagValue(objetivo, 'h') != _id ||
        (objetivo.kind >= 39000 && objetivo.kind <= 39005)) {
      _ok(
          false,
          'invalid: el evento no pertenece a este grupo '
          '(NIP-29)');
      return;
    }
    final db = sesion.almacen.db;
    db.execute('INSERT OR IGNORE INTO borrados_id (id, pubkey) VALUES (?, ?)',
        [objetivoId, objetivo.pubkey]);
    db.execute('DELETE FROM event_tags WHERE event_id = ?', [objetivoId]);
    db.execute('DELETE FROM events WHERE id = ?', [objetivoId]);
    _guardarYDifundir(info: 'info: evento borrado del grupo');
  }

  /// 9008 delete-group: purga historia, metadata e invites.
  ///
  /// Kind 9008 delete-group: admin-only; purges the group
  /// history, its published state and its invite codes.
  void _deleteGroup() {
    if (!_vigente.isAdmin(e.pubkey)) {
      _ok(
          false,
          'restricted: solo un admin puede borrar el '
          'grupo (NIP-29)');
      return;
    }
    _ok(true, 'info: grupo $_id borrado');
    broadcastGroup(sesion, e);
    final db = sesion.almacen.db;
    final ids = db.select(
        'SELECT id FROM events WHERE id IN (SELECT event_id FROM '
        "event_tags WHERE name = 'h' AND value = ?) UNION "
        'SELECT id FROM events WHERE kind BETWEEN 39000 AND 39005 '
        'AND id IN (SELECT event_id FROM event_tags '
        "WHERE name = 'd' AND value = ?)",
        [_id, _id]);
    for (final f in ids) {
      db.execute('DELETE FROM event_tags WHERE event_id = ?', [f['id']]);
      db.execute('DELETE FROM events WHERE id = ?', [f['id']]);
    }
    ensureGroupInvites(sesion);
    db.execute('DELETE FROM nip29_invites WHERE grupo = ?', [_id]);
    invalidateGroupCache(sesion, _id);
  }

  /// 9010 update-pin-list: pins e/a, solo admin.
  ///
  /// Kind 9010 update-pin-list: admin-only; pins are `e`
  /// tags with event ids and `a` tags with addressable
  /// coordinates.
  void _updatePinList() {
    if (!_vigente.isAdmin(e.pubkey)) {
      _ok(
          false,
          'restricted: solo un admin puede fijar eventos '
          '(NIP-29)');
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
    _guardarYDifundir(pins: true);
  }
}

/// Maneja moderación/join/leave NIP-29. true si lo consumió
/// (siempre responde OK); false si no es evento especial.
///
/// Handles a NIP-29 moderation, join or leave event.
/// Returns true when it consumed the event (always
/// answering OK); false when it is not a special group
/// event and the regular path should keep processing it.
bool manejarEventoGrupo(Sesion sesion, ConexionWs ws, Event e) =>
    ManejadorModeracionGrupo(sesion, ws, e).manejar();
