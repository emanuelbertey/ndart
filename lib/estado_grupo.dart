/// Estado de un grupo NIP-29 reconstruido de su secuencia de
/// moderación: miembros, roles, metadata, flags y pins.
///
/// State of a NIP-29 group rebuilt from its moderation
/// sequence: members, roles, metadata, flags and pins.
library;

import 'evento.dart';

/// Patrón de una pubkey o id en hex de 64 caracteres.
///
/// Pattern for a 64-character hex pubkey or id.
const hex64Grupo = r'^[0-9a-f]{64}$';

/// Roles con privilegios de moderación en el grupo.
///
/// Roles with moderation privileges in the group.
const rolesPrivilegiadosGrupo = {'admin', 'moderator'};

/// Flags de grupo reconocidos en la metadata (NIP-29).
///
/// Group flags recognized in the metadata (NIP-29).
const flagsGrupo = {'private', 'restricted', 'hidden', 'closed'};

/// Campos de metadata de grupo reconocidos (NIP-29).
///
/// Recognized group metadata fields (NIP-29).
const camposGrupo = {'name', 'picture', 'banner', 'about'};

/// Estado reconstruido de un grupo NIP-29: se llena aplicando
/// en orden los eventos de moderación y metadata del grupo.
///
/// Rebuilt state of a NIP-29 group: it is filled by applying
/// the group's moderation and metadata events in order.
class EstadoGrupo {
  /// Crea el estado vacío del grupo [id].
  ///
  /// Creates the empty state for group [id].
  EstadoGrupo(this.id);

  /// Id del grupo (valor del tag `h`/`d`).
  ///
  /// Group id (the `h`/`d` tag value).
  final String id;

  /// Si el grupo existe (fue creado y no borrado).
  ///
  /// Whether the group exists (was created and not deleted).
  bool existe = false;

  /// Pubkeys de los miembros actuales.
  ///
  /// Pubkeys of the current members.
  final miembros = <String>{};

  /// Roles por pubkey (p. ej. `admin`, `moderator`).
  ///
  /// Roles by pubkey (e.g. `admin`, `moderator`).
  final roles = <String, Set<String>>{};

  /// Campos de metadata vigentes (`name`, `about`, ...).
  ///
  /// Current metadata fields (`name`, `about`, ...).
  final campos = <String, String>{};

  /// Flags vigentes (`private`, `hidden`, ...).
  ///
  /// Current flags (`private`, `hidden`, ...).
  final flags = <String>{};

  /// Kinds admitidos según `supported_kinds`, o null si la
  /// metadata no lo declara.
  ///
  /// Kinds allowed per `supported_kinds`, or null when the
  /// metadata does not declare it.
  List<int>? supportedKinds;

  /// Pins del grupo, cada uno como lista de strings del tag.
  ///
  /// The group's pins, each one as the tag's list of strings.
  final pins = <List<String>>[];

  /// Si el grupo es privado (flag `private`).
  ///
  /// Whether the group is private (`private` flag).
  bool get privado => flags.contains('private');

  /// Si el grupo es restringido (flag `restricted`).
  ///
  /// Whether the group is restricted (`restricted` flag).
  bool get restringido => flags.contains('restricted');

  /// Si el grupo está oculto (flag `hidden`).
  ///
  /// Whether the group is hidden (`hidden` flag).
  bool get oculto => flags.contains('hidden');

  /// Si el grupo está cerrado (flag `closed`).
  ///
  /// Whether the group is closed (`closed` flag).
  bool get cerrado => flags.contains('closed');

  /// Si [pubkey] tiene el rol `admin` en el grupo.
  ///
  /// Whether [pubkey] holds the `admin` role in the group.
  bool esAdmin(String pubkey) => roles[pubkey]?.contains('admin') ?? false;

  /// Si [pubkey] es moderador (o admin) del grupo.
  ///
  /// Whether [pubkey] is a moderator (or admin) of the group.
  bool esModerador(String pubkey) =>
      esAdmin(pubkey) || (roles[pubkey]?.contains('moderator') ?? false);
}

/// Aplica la metadata completa de un 9002/39000/9007 sobre
/// [estado]: campos, flags y supported_kinds quedan como dice
/// el evento (lo que no viene, se va).
///
/// Applies the full metadata of a 9002/39000/9007 event to
/// [estado]: fields, flags and supported_kinds end up exactly
/// as the event says (whatever is absent is removed).
void aplicarMetadataGrupo(EstadoGrupo estado, Evento e) {
  estado.campos.clear();
  estado.flags.clear();
  estado.supportedKinds = null;
  for (final t in e.tags) {
    if (t.isEmpty) continue;
    if (camposGrupo.contains(t[0]) && t.length >= 2) {
      estado.campos[t[0]] = t[1];
    } else if (flagsGrupo.contains(t[0])) {
      estado.flags.add(t[0]);
    } else if (t[0] == 'supported_kinds') {
      estado.supportedKinds = [
        for (final v in t.sublist(1))
          if (int.tryParse(v) != null) int.parse(v),
      ];
    }
  }
}
