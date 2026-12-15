/// Membresía NIP-29: crear invitación (9009), join (9021) y
/// leave (9022). Ni el código ni el join/leave se guardan: la
/// secuencia canónica es el 9000/9001 que emite el relay.
///
/// NIP-29 membership: create-invite (9009), join (9021) and
/// leave (9022). Neither the invite code nor the join/leave
/// request is stored: the canonical sequence is the 9000/9001
/// event the relay itself issues.
library;

import 'conexion_ws.dart';

import 'cache_grupos.dart';
import 'estado_grupo.dart';
import 'evento.dart';
import 'invitaciones_grupo.dart';
import 'porton_grupo.dart';
import 'publicacion_grupo.dart';
import 'reconstruccion_grupo.dart';
import 'sesion.dart';
import 'tags_grupo.dart';

/// Una instancia por evento de membresía: sesión, conexión,
/// evento, grupo, estado vigente y respuesta OK por constructor.
///
/// One instance per membership event: the session, connection,
/// event, group id, current group state and the OK reply
/// callback all arrive through the constructor.
class ManejadorMembresiaGrupo {
  /// Creates the handler for one membership event.
  ManejadorMembresiaGrupo(
      this.sesion, this.ws, this.e, this._id, this._estado, this._ok);

  /// The session that received the event.
  final Sesion sesion;

  /// The WebSocket connection the event arrived on.
  final ConexionWs ws;

  /// The membership event being handled (9009, 9021 or 9022).
  final Evento e;
  final String _id;
  final EstadoGrupo _estado;
  final void Function(bool aceptado, String motivo) _ok;

  EstadoGrupo get _vigente => _estado;

  /// 9009 create-invite: código solo como hash, sin difundir.
  ///
  /// Handles a kind 9009 create-invite: admin-only, requires a
  /// `code` tag, and stores only the code's hash bound to the
  /// group; the event is never broadcast.
  void crearInvitacion() {
    if (!_vigente.esAdmin(e.pubkey)) {
      _ok(
          false,
          'restricted: solo un admin puede crear '
          'invitaciones (NIP-29)');
      return;
    }
    final code = tag1DeGrupo(e, 'code');
    if (code == null || code.isEmpty) {
      _ok(false, 'invalid: create-invite exige tag code (NIP-29)');
      return;
    }
    asegurarInvitesGrupo(sesion);
    sesion.almacen.db.execute(
        'INSERT OR IGNORE INTO nip29_invites (grupo, hash) '
        'VALUES (?, ?)',
        [_id, hashInviteGrupo(_id, code)]);
    _ok(true, 'info: invitación creada para $_id');
  }

  /// 9021 join request: abierto o con código de invitación.
  ///
  /// Handles a kind 9021 join request: open groups accept it
  /// directly, closed groups only with a valid unused invite
  /// code (which is then consumed). On success the relay signs
  /// and stores a kind 9000 put-user event, broadcasts it and
  /// republishes the group state.
  void unirse() {
    if (_vigente.miembros.contains(e.pubkey)) {
      _ok(false, 'duplicate: ya sos miembro de $_id');
      return;
    }
    final code = tag1DeGrupo(e, 'code');
    var conInvite = false;
    if (code != null && code.isNotEmpty) {
      asegurarInvitesGrupo(sesion);
      final filas = sesion.almacen.db.select(
          'SELECT usado FROM nip29_invites '
          'WHERE grupo = ? AND hash = ?',
          [_id, hashInviteGrupo(_id, code)]);
      conInvite = filas.isNotEmpty && filas.first['usado'] == 0;
      if (!conInvite) {
        _ok(
            false,
            'restricted: código de invitación inválido o '
            'ya usado (NIP-29)');
        return;
      }
    }
    if (_vigente.cerrado && !conInvite) {
      _ok(
          false,
          'restricted: grupo cerrado, join ignorado sin '
          'código de invitación (NIP-29)');
      return;
    }
    if (sesion.identidad == null) {
      _ok(
          false,
          'restricted: relay sin identidad no puede '
          'aceptar joins (NIP-29)');
      return;
    }
    if (conInvite) {
      sesion.almacen.db.execute(
          'UPDATE nip29_invites SET usado = 1 '
          'WHERE grupo = ? AND hash = ?',
          [_id, hashInviteGrupo(_id, code!)]);
    }
    final alta = Evento.crear(sesion.identidad!.claves,
        kind: 9000,
        content: 'join aceptado por el relay',
        tags: [
          ['h', _id],
          ['p', e.pubkey],
        ]);
    sesion.almacen.guardar(alta);
    invalidarCacheGrupo(sesion, _id);
    _ok(true, 'info: bienvenido a $_id');
    difundirGrupo(sesion, alta);
    publicarEstadoGrupo(sesion, estadoGrupo(sesion, _id)!, metadata: false);
  }

  /// 9022 leave request: baja firmada por el relay.
  ///
  /// Handles a kind 9022 leave request from a current member:
  /// the relay signs and stores a kind 9001 remove-user event,
  /// broadcasts it and republishes the group state.
  void salir() {
    if (!_vigente.miembros.contains(e.pubkey)) {
      _ok(false, 'duplicate: no sos miembro de $_id');
      return;
    }
    if (sesion.identidad == null) {
      _ok(
          false,
          'restricted: relay sin identidad no puede '
          'procesar leaves (NIP-29)');
      return;
    }
    final baja = Evento.crear(sesion.identidad!.claves,
        kind: 9001,
        content: 'leave procesado por el relay',
        tags: [
          ['h', _id],
          ['p', e.pubkey],
        ]);
    sesion.almacen.guardar(baja);
    invalidarCacheGrupo(sesion, _id);
    _ok(true, 'info: saliste de $_id');
    difundirGrupo(sesion, baja);
    final vigente = estadoGrupo(sesion, _id);
    if (vigente != null) {
      publicarEstadoGrupo(sesion, vigente, metadata: false);
    }
  }
}
